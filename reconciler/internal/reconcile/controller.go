package reconcile

import (
	"context"
	"fmt"
	"regexp"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/predicate"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/api/v1alpha1"
	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/internal/plane"
)

// ConditionProjected is the condition type this agent manages on a Tenant.
const ConditionProjected = "JurisdictionProjected"

// TenantReconciler projects jurisdiction onto namespaces in THIS plane.
//
// It runs inside the data plane and never dials out to another cluster. The
// Tenant objects it reads are delivered into this cluster by a pull-based
// GitOps agent, so the control plane holds no credentials for this plane and
// opens no connection to it. That is what keeps auditor question 3
// ("can anyone outside the boundary reach an admin credential?") answerable.
type TenantReconciler struct {
	client.Client

	// Known is the set of member states the platform recognises.
	Known []string
}

// Reconcile applies Decide's verdict for one Tenant.
func (r *TenantReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	l := log.FromContext(ctx)

	var t v1alpha1.Tenant
	if err := r.Get(ctx, req.NamespacedName, &t); err != nil {
		if apierrors.IsNotFound(err) {
			// Deliberately no cleanup. Deleting a tenant's namespace because
			// its Tenant object vanished would make an accidental `kubectl
			// delete tenant` destroy running regulated workloads. Removal is
			// an explicit, human-run operation.
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, err
	}

	// Read the plane's own identity every reconcile. This is a cache read, and
	// re-reading means a corrected ConfigMap takes effect without a restart.
	id, err := plane.Read(ctx, r.Client)
	if err != nil {
		// Fail closed and loudly: do not fall back to "no jurisdiction".
		l.Error(err, "cannot establish this plane's jurisdiction; projecting nothing")
		r.setCondition(ctx, &t, metav1.ConditionFalse, CodeNoPlaneIdentity, err.Error(), "")
		return ctrl.Result{}, err
	}

	d := Decide(&t, id.Jurisdiction, r.Known)

	switch d.Action {
	case ActionSkip:
		// The common case: one repository describes every plane.
		//
		// Quiet in the log (V(1) is off in production) but NOT silent on the
		// object. An empty status cannot distinguish "this plane looked at the
		// tenant and declined it" from "the reconciler never saw it", and that
		// is exactly the question an auditor asks about a tenant belonging to
		// another member state. The condition says which.
		l.V(1).Info("not this jurisdiction", "tenant", t.Name,
			"tenantJurisdiction", t.Spec.Jurisdiction.Primary, "plane", id.Jurisdiction)
		r.setCondition(ctx, &t, metav1.ConditionFalse, d.Code, d.Message, "")
		return ctrl.Result{}, nil

	case ActionReject:
		l.Info("refusing to project tenant", "tenant", t.Name, "code", d.Code, "reason", d.Message)
		r.setCondition(ctx, &t, metav1.ConditionFalse, d.Code, d.Message, "")
		// Not an error return: retrying will not fix a malformed Tenant, and
		// a hot requeue loop would bury the condition in log noise.
		return ctrl.Result{}, nil

	case ActionProject:
		wrote, err := r.ensureNamespace(ctx, d)
		if err != nil {
			r.setCondition(ctx, &t, metav1.ConditionFalse, "ProjectionFailed", err.Error(), "")
			return ctrl.Result{}, err
		}
		// The info line is the record of who wrote the jurisdiction label, so
		// it is logged only when a write happened. The reconciler's own re-add
		// after a label strip triggers a second reconcile that finds the label
		// already correct; logging "projected" there reported a write that
		// never took place.
		if wrote {
			l.Info("projected jurisdiction", "tenant", t.Name,
				"namespace", d.Namespace, "jurisdiction", id.Jurisdiction)
		} else {
			l.V(1).Info("jurisdiction already projected", "tenant", t.Name,
				"namespace", d.Namespace, "jurisdiction", id.Jurisdiction)
		}
		r.setCondition(ctx, &t, metav1.ConditionTrue, d.Code, d.Message, id.Jurisdiction)
		return ctrl.Result{}, nil
	}

	return ctrl.Result{}, fmt.Errorf("unhandled action %q", d.Action)
}

// ensureNamespace creates the tenant namespace, or adds the sovereignty labels
// to one that already exists -- Terraform bootstraps these namespaces, so
// adoption rather than creation is the normal path.
//
// Only the three labels this agent owns are written. Everything else on the
// namespace is left untouched, so a merge patch is used rather than an update.
//
// It reports whether it wrote to the API server: true for a create or a patch,
// false when the namespace already carried every label.
func (r *TenantReconciler) ensureNamespace(ctx context.Context, d Decision) (bool, error) {
	var ns corev1.Namespace
	err := r.Get(ctx, types.NamespacedName{Name: d.Namespace}, &ns)

	if apierrors.IsNotFound(err) {
		ns = corev1.Namespace{
			ObjectMeta: metav1.ObjectMeta{
				Name:   d.Namespace,
				Labels: d.Labels,
			},
		}
		if err := r.Create(ctx, &ns); err != nil {
			if apierrors.IsAlreadyExists(err) {
				// Someone else created it between the read and the create;
				// the next reconcile labels it.
				return false, nil
			}
			return false, fmt.Errorf("creating namespace %s: %w", d.Namespace, err)
		}
		return true, nil
	}
	if err != nil {
		return false, fmt.Errorf("reading namespace %s: %w", d.Namespace, err)
	}

	// Already correct? Do nothing, so a steady state produces no API writes.
	drift := false
	for k, v := range d.Labels {
		if ns.Labels[k] != v {
			drift = true
			break
		}
	}
	if !drift {
		return false, nil
	}

	patch := client.MergeFrom(ns.DeepCopy())
	if ns.Labels == nil {
		ns.Labels = map[string]string{}
	}
	for k, v := range d.Labels {
		ns.Labels[k] = v
	}
	if err := r.Patch(ctx, &ns, patch); err != nil {
		return false, fmt.Errorf("labelling namespace %s: %w", d.Namespace, err)
	}
	return true, nil
}

func (r *TenantReconciler) setCondition(
	ctx context.Context, t *v1alpha1.Tenant,
	status metav1.ConditionStatus, reason, message, projected string,
) {
	// Reason must be a valid CamelCase-ish token; the finding codes are
	// SCREAMING_SNAKE, which the API server rejects. Normalise.
	changed := meta.SetStatusCondition(&t.Status.Conditions, metav1.Condition{
		Type:               ConditionProjected,
		Status:             status,
		Reason:             sanitiseReason(reason),
		Message:            message,
		ObservedGeneration: t.Generation,
	})
	// A steady state writes nothing, here as for the namespace.
	if !changed && t.Status.ObservedGeneration == t.Generation &&
		t.Status.ProjectedJurisdiction == projected {
		return
	}
	t.Status.ObservedGeneration = t.Generation
	t.Status.ProjectedJurisdiction = projected

	if err := r.Status().Update(ctx, t); err != nil {
		log.FromContext(ctx).Error(err, "updating Tenant status", "tenant", t.Name)
	}
}

// alreadyCamel matches a reason that is already in Kubernetes' conventional
// form, so normalising it would only damage it: NotThisJurisdiction became
// Notthisjurisdiction before this check existed, and that string is what an
// operator reads in the STATUS column of `kubectl get tenants`.
//
// It insists on a lowercase letter somewhere, so an all-caps single word like
// FORBIDDEN still gets title-cased.
var alreadyCamel = regexp.MustCompile(`^[A-Z][A-Za-z0-9]*[a-z][A-Za-z0-9]*$`)

// sanitiseReason turns the SCREAMING_SNAKE finding codes into the CamelCase
// that Kubernetes conventionally uses for a condition reason:
// DR_OUTSIDE_JURISDICTION becomes DrOutsideJurisdiction.
//
// This is about readability, not validity. The pattern metav1.Condition (and
// the Tenant CRD) enforce is ^[A-Za-z]([A-Za-z0-9_,:]*[A-Za-z0-9_])?$, which
// permits underscores -- the raw code would be accepted. What the pattern does
// reject is a hyphen, a space, a leading digit or a trailing underscore, and
// the loop below removes all four. TestEveryReasonMatchesTheCRDPattern checks
// the result against the pattern read out of the CRD, so the two cannot drift.
func sanitiseReason(code string) string {
	if alreadyCamel.MatchString(code) {
		return code
	}
	out := make([]rune, 0, len(code))
	upperNext := true
	for _, c := range code {
		if c == '_' || c == '-' || c == ' ' {
			upperNext = true
			continue
		}
		if upperNext {
			if c >= 'a' && c <= 'z' {
				c = c - 'a' + 'A'
			}
			upperNext = false
		} else if c >= 'A' && c <= 'Z' {
			c = c - 'A' + 'a'
		}
		out = append(out, c)
	}
	if len(out) == 0 {
		return "Unknown"
	}
	return string(out)
}

// SetupWithManager wires the controller.
//
// Three sources, and each one closes a window the others leave open:
//
//   - Tenants, the objects this controller is about.
//   - the plane-identity ConfigMap: correcting a plane's jurisdiction
//     re-evaluates every Tenant instead of waiting for an unrelated event.
//   - tenant NAMESPACES, so that the label this agent owns is restored when
//     something else removes it.
//
// The namespace watch is not a convenience. Without it the projection is not
// continuous, it is event-driven on Tenants alone, and nothing in this cluster
// would notice a namespace losing its jurisdiction label until the next Tenant
// write or the manager's resync -- hours, by default. That matters because of
// how residency-namespace-vs-plane is written: its first rule has a
// precondition requiring a non-empty jurisdiction label, so an UNLABELLED
// namespace does not fail that rule, it disappears from it. Pods created
// afterwards are still refused by the policy's second rule, but pods already
// running keep running in a namespace that no longer claims a jurisdiction.
// Stripping the label was therefore a way to quietly leave the residency
// regime. With this watch, the label is back within a reconcile.
func (r *TenantReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&v1alpha1.Tenant{}).
		Watches(&corev1.ConfigMap{}, r.planeIdentityHandler(mgr)).
		Watches(&corev1.Namespace{}, TenantNamespaceHandler(),
			// Creates and deletes always pass; updates only when a label
			// changed. Namespaces are written for many unrelated reasons and
			// this controller only cares about one field.
			builder.WithPredicates(predicate.LabelChangedPredicate{})).
		Named("tenant-jurisdiction").
		Complete(r)
}

// TenantNamespaceHandler maps a namespace event back to the Tenant that owns
// the namespace, so the reconciler re-projects its labels.
func TenantNamespaceHandler() handler.EventHandler {
	return handler.EnqueueRequestsFromMapFunc(
		func(_ context.Context, obj client.Object) []reconcile.Request {
			return tenantNamespaceRequests(obj)
		})
}

// tenantNamespaceRequests is the mapping itself, kept separate from the
// handler so it can be asserted directly. It is the whole of the self-healing
// behaviour, and driving it through an EventHandler would need a fake
// workqueue to prove something this small.
func tenantNamespaceRequests(obj client.Object) []reconcile.Request {
	tenant, ok := TenantFor(obj.GetName())
	if !ok {
		// Not a tenant namespace. Every cluster has many of these and none of
		// them concern this controller.
		return nil
	}
	// The Tenant may not exist -- any namespace named vcluster-* lands here.
	// Reconcile's Get returns NotFound and does nothing, which is cheaper than
	// filtering with a List on every namespace event.
	return []reconcile.Request{{
		NamespacedName: types.NamespacedName{Name: tenant},
	}}
}

// planeIdentityHandler re-queues every Tenant when this plane's identity
// changes. Without it, fixing a mislabelled plane would leave stale
// projections until something else touched each Tenant.
func (r *TenantReconciler) planeIdentityHandler(mgr ctrl.Manager) handler.EventHandler {
	return handler.EnqueueRequestsFromMapFunc(
		func(ctx context.Context, obj client.Object) []reconcile.Request {
			if obj.GetName() != plane.ConfigMapName || obj.GetNamespace() != plane.ConfigMapNamespace {
				return nil
			}
			var list v1alpha1.TenantList
			if err := mgr.GetClient().List(ctx, &list); err != nil {
				log.FromContext(ctx).Error(err, "listing Tenants after plane-identity change")
				return nil
			}
			reqs := make([]reconcile.Request, 0, len(list.Items))
			for i := range list.Items {
				reqs = append(reqs, reconcile.Request{
					NamespacedName: types.NamespacedName{Name: list.Items[i].Name},
				})
			}
			return reqs
		})
}
