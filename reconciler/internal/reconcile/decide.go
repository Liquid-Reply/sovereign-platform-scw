// Package reconcile holds the agent's decision logic and its controller.
//
// Decide is deliberately a pure function with no Kubernetes client, no I/O and
// no clock. Every residency rule lives here so it can be exercised by table
// tests rather than by standing up clusters. The controller in controller.go
// does nothing but apply what Decide returns.
package reconcile

import (
	"fmt"
	"slices"
	"strings"

	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/api/v1alpha1"
)

// Action is what the controller should do about one Tenant.
type Action string

const (
	// ActionProject means this tenant belongs in this plane: ensure its
	// namespace exists and carries this plane's jurisdiction label.
	ActionProject Action = "Project"

	// ActionSkip means the tenant belongs to a different jurisdiction. Not an
	// error: one git repository describes every plane, so each agent ignores
	// most of what it reads.
	ActionSkip Action = "Skip"

	// ActionReject means the tenant is unsafe or malformed. The controller
	// writes a condition and changes nothing. It never partially applies.
	ActionReject Action = "Reject"
)

// Finding codes. These match the codes emitted by audits/audit.sh so that a
// controller condition and an audit report name the same problem the same way.
const (
	CodeOK                    = "Projected"
	CodeNotThisJurisdiction   = "NotThisJurisdiction"
	CodeNoPlaneIdentity       = "NO_PLANE_IDENTITY"
	CodeMissingJurisdiction   = "MISSING_JURISDICTION"
	CodeUnknownJurisdiction   = "UNKNOWN_JURISDICTION"
	CodeUnknownDataClass      = "UNKNOWN_DATACLASS"
	CodeDROutsideJurisdiction = "DR_OUTSIDE_JURISDICTION"
	CodeCrossBorderReads      = "CROSS_BORDER_READS_ON_REGULATED"
	CodeTelemetryLeaves       = "TELEMETRY_LEAVES_PLANE"
)

// Decision is the outcome for one Tenant in one plane.
type Decision struct {
	Action    Action
	Namespace string
	Labels    map[string]string
	Code      string
	Message   string
}

// Decide resolves what this plane should do about a Tenant.
//
// plane is this cluster's own jurisdiction, read from the plane-identity
// ConfigMap. known is the set of member states the platform recognises.
//
// Order matters. The plane's own identity is checked first: an agent that does
// not know where it is standing must not write a jurisdiction label at all.
func Decide(t *v1alpha1.Tenant, plane string, known []string) Decision {
	// 1. Can this agent know where it is? If not, do nothing. Failing closed
	//    here is the difference between a bug and a residency breach.
	if plane == "" {
		return Decision{
			Action:  ActionReject,
			Code:    CodeNoPlaneIdentity,
			Message: "this plane has no jurisdiction in its plane-identity ConfigMap; refusing to project any label",
		}
	}

	primary := t.Spec.Jurisdiction.Primary

	// 2. Malformed jurisdiction is rejected by every plane, not just the one
	//    that would have owned it -- nobody owns a tenant with no jurisdiction.
	if primary == "" {
		return Decision{
			Action:  ActionReject,
			Code:    CodeMissingJurisdiction,
			Message: "spec.jurisdiction.primary is empty; a tenant must name a member state",
		}
	}
	if !slices.Contains(known, primary) {
		return Decision{
			Action: ActionReject,
			Code:   CodeUnknownJurisdiction,
			Message: fmt.Sprintf(
				"spec.jurisdiction.primary %q is not a recognised member state (known: %v); note that %q is not a jurisdiction",
				primary, known, "eu"),
		}
	}

	// 3. Not ours. One repository describes all planes, so this is the common
	//    case and must stay quiet.
	if primary != plane {
		return Decision{
			Action: ActionSkip,
			Code:   CodeNotThisJurisdiction,
			Message: fmt.Sprintf("tenant is pinned to %q; this plane is %q",
				primary, plane),
		}
	}

	// 4. Ours. Re-check the rules the CRD's CEL validation also enforces.
	//    Not redundant: this agent may read tenants from a git mirror that no
	//    API server has validated, and defence in depth is the whole point of
	//    a residency control.
	switch t.Spec.DataClass {
	case v1alpha1.DataClassRegulated, v1alpha1.DataClassInternal, v1alpha1.DataClassPublic:
	default:
		return Decision{
			Action:  ActionReject,
			Code:    CodeUnknownDataClass,
			Message: fmt.Sprintf("spec.dataClass %q is not recognised", t.Spec.DataClass),
		}
	}

	if t.Spec.DataClass == v1alpha1.DataClassRegulated {
		if dr := t.Spec.Jurisdiction.DR; dr != "" && dr != primary {
			return Decision{
				Action: ActionReject,
				Code:   CodeDROutsideJurisdiction,
				Message: fmt.Sprintf(
					"regulated tenant has DR in %q but primary is %q; both being in the EU is not sufficient",
					dr, primary),
			}
		}
		if t.Spec.Jurisdiction.CrossBorderReads {
			return Decision{
				Action:  ActionReject,
				Code:    CodeCrossBorderReads,
				Message: "regulated tenant enables crossBorderReads",
			}
		}
	}

	if !t.Spec.TelemetryInPlane() {
		return Decision{
			Action:  ActionReject,
			Code:    CodeTelemetryLeaves,
			Message: "observability.inPlane is false; telemetry would cross the plane boundary",
		}
	}

	// 5. Project.
	//
	// SECURITY INVARIANT: the jurisdiction label is sourced from `plane`, the
	// cluster's own identity -- never from t.Spec.Jurisdiction.Primary, even
	// though the two are equal on this path. Reading it from the Tenant would
	// mean a tampered git mirror could make this plane label a namespace with
	// some other jurisdiction, and the residency policies would then compare
	// that forged value against the plane and let it through.
	//
	// Keep the right-hand side of the comparison out of attacker reach.
	return Decision{
		Action:    ActionProject,
		Namespace: NamespaceFor(t.Name),
		Labels: map[string]string{
			v1alpha1.JurisdictionLabel: plane,
			v1alpha1.TenantLabel:       t.Name,
			v1alpha1.ManagedByLabel:    v1alpha1.ManagedByValue,
		},
		Code:    CodeOK,
		Message: fmt.Sprintf("projected jurisdiction %q", plane),
	}
}

// namespacePrefix is shared by NamespaceFor and TenantFor so the mapping and
// its inverse cannot drift apart.
const namespacePrefix = "vcluster-"

// NamespaceFor returns the namespace a tenant's workloads live in. It matches
// the naming the Terraform vcluster-fleet module uses, so the agent adopts the
// namespaces Terraform bootstrapped rather than creating duplicates.
func NamespaceFor(tenant string) string { return namespacePrefix + tenant }

// TenantFor is the inverse: the Tenant a namespace belongs to, if any.
//
// The controller watches namespaces and has to answer "which Tenant should I
// re-reconcile?" from the event alone. It derives that from the NAME rather
// than from a label, deliberately: the event this exists to catch is a label
// being stripped, and an answer that depends on another label on the same
// object would be defeated by stripping that one too.
func TenantFor(namespace string) (string, bool) {
	tenant, ok := strings.CutPrefix(namespace, namespacePrefix)
	if !ok || tenant == "" {
		return "", false
	}
	return tenant, true
}
