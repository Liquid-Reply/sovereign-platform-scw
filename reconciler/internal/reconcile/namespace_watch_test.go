package reconcile

import (
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/predicate"
)

// The namespace watch is what makes label projection continuous rather than
// Tenant-event-driven. Before it existed, removing the jurisdiction label from
// a tenant namespace took that namespace out of
// residency-namespace-vs-plane's first rule entirely -- its precondition
// requires a non-empty label -- and nothing restored it until the next Tenant
// write. These tests pin the mapping that fixes that.

func TestNamespaceMapsBackToItsTenant(t *testing.T) {
	for _, tc := range []struct {
		namespace string
		want      string // "" means: enqueue nothing
	}{
		{"vcluster-team-research", "team-research"},
		{"vcluster-team-data-platform", "team-data-platform"},

		// Namespaces that are not tenant namespaces must not enqueue anything.
		// A handler that returned a request for every namespace event would
		// reconcile on kube-system and on every unrelated namespace in the
		// cluster.
		{"kube-system", ""},
		{"sovereignty-system", ""},
		{"default", ""},
		{"kyverno", ""},

		// The prefix alone is not a tenant: NamespaceFor("") would produce it,
		// and enqueueing a Tenant named "" asks the API server for nonsense.
		{"vcluster-", ""},
	} {
		reqs := tenantNamespaceRequests(&corev1.Namespace{
			ObjectMeta: metav1.ObjectMeta{Name: tc.namespace},
		})

		if tc.want == "" {
			if len(reqs) != 0 {
				t.Errorf("namespace %q enqueued %v, want nothing", tc.namespace, reqs)
			}
			continue
		}
		if len(reqs) != 1 {
			t.Fatalf("namespace %q enqueued %d requests, want 1", tc.namespace, len(reqs))
		}
		if got := reqs[0].Name; got != tc.want {
			t.Errorf("namespace %q enqueued Tenant %q, want %q", tc.namespace, got, tc.want)
		}
		// Tenants are cluster-scoped. A request carrying a namespace would
		// look up the wrong object and silently find nothing.
		if ns := reqs[0].Namespace; ns != "" {
			t.Errorf("namespace %q enqueued a namespaced request (%q); Tenants are cluster-scoped", tc.namespace, ns)
		}
	}
}

// NamespaceFor and TenantFor are a pair. If they ever disagree, a namespace
// event maps to a Tenant that does not exist and the self-healing silently
// stops working -- with no error anywhere, because Reconcile treats a missing
// Tenant as a normal condition.
func TestNamespaceAndTenantMappingRoundTrip(t *testing.T) {
	for _, tenant := range []string{
		"team-research", "team-data-platform", "team-frontend", "a", "x-y-z",
	} {
		got, ok := TenantFor(NamespaceFor(tenant))
		if !ok {
			t.Errorf("TenantFor(NamespaceFor(%q)) did not recognise its own output", tenant)
			continue
		}
		if got != tenant {
			t.Errorf("round trip of %q produced %q", tenant, got)
		}
	}
}

// The watch filters with predicate.LabelChangedPredicate, and
// SetupWithManager's comment makes claims about what that delivers. This pins
// those semantics against a controller-runtime upgrade that changes them.
//
// Be clear about what it does NOT prove: the builder is not introspectable, so
// nothing here asserts that the controller actually passes this predicate.
// That wiring is only verifiable against a real API server -- see the kind
// check in the runbook.
func TestOnlyLabelChangesWakeTheController(t *testing.T) {
	p := predicate.LabelChangedPredicate{}

	labelled := func(j string) *corev1.Namespace {
		ns := &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{
			Name:   "vcluster-team-research",
			Labels: map[string]string{"sovereignty.liquidreply.io/tenant": "team-research"},
		}}
		if j != "" {
			ns.Labels["sovereignty.liquidreply.io/jurisdiction"] = j
		}
		return ns
	}

	// The event this whole mechanism exists for: the label is stripped.
	if !p.Update(event.UpdateEvent{ObjectOld: labelled("fr"), ObjectNew: labelled("")}) {
		t.Error("stripping the jurisdiction label did not pass the predicate; the label would stay stripped")
	}
	// And the label being forged to another value.
	if !p.Update(event.UpdateEvent{ObjectOld: labelled("fr"), ObjectNew: labelled("nl")}) {
		t.Error("changing the jurisdiction label did not pass the predicate")
	}
	// An unrelated write must not.
	same := labelled("fr")
	other := labelled("fr")
	other.ResourceVersion = "999"
	if p.Update(event.UpdateEvent{ObjectOld: same, ObjectNew: other}) {
		t.Error("a write that changed no label passed the predicate; every namespace write would reconcile")
	}
	// A namespace appearing must always be considered: on a plane where
	// Terraform creates the namespace, this is the event that labels it.
	if !p.Create(event.CreateEvent{Object: labelled("")}) {
		t.Error("namespace creation did not pass the predicate; a new tenant namespace would never be labelled")
	}
}

// TenantNamespaceHandler must remain a handler.EventHandler: SetupWithManager
// passes it to Watches, and a signature change there would be a build error in
// a different file.
var _ handler.EventHandler = TenantNamespaceHandler()
