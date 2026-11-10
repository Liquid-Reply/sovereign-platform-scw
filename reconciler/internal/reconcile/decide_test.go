package reconcile

import (
	"strings"
	"testing"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/api/v1alpha1"
)

var known = []string{"fr", "nl", "pl"}

func tenant(name string, mutate func(*v1alpha1.Tenant)) *v1alpha1.Tenant {
	t := &v1alpha1.Tenant{
		ObjectMeta: metav1.ObjectMeta{Name: name},
		Spec: v1alpha1.TenantSpec{
			TenancyTier: "pro",
			Jurisdiction: v1alpha1.Jurisdiction{
				Primary:          "fr",
				DR:               "fr",
				CrossBorderReads: false,
			},
			DataClass: v1alpha1.DataClassRegulated,
		},
	}
	if mutate != nil {
		mutate(t)
	}
	return t
}

func boolPtr(b bool) *bool { return &b }

func TestDecide(t *testing.T) {
	cases := []struct {
		name       string
		tenant     *v1alpha1.Tenant
		plane      string
		wantAction Action
		wantCode   string
	}{
		{
			name:       "regulated fr tenant in fr plane is projected",
			tenant:     tenant("team-data-platform", nil),
			plane:      "fr",
			wantAction: ActionProject,
			wantCode:   CodeOK,
		},
		{
			name:       "fr tenant in nl plane is skipped, not rejected",
			tenant:     tenant("team-data-platform", nil),
			plane:      "nl",
			wantAction: ActionSkip,
			wantCode:   CodeNotThisJurisdiction,
		},
		{
			name: "unregulated tenant may have DR in another member state",
			tenant: tenant("team-research", func(x *v1alpha1.Tenant) {
				x.Spec.DataClass = v1alpha1.DataClassPublic
				x.Spec.Jurisdiction.DR = "nl"
				x.Spec.Jurisdiction.CrossBorderReads = true
			}),
			plane:      "fr",
			wantAction: ActionProject,
			wantCode:   CodeOK,
		},
		{
			name: "regulated tenant may not have DR in another member state",
			tenant: tenant("team-bad-dr", func(x *v1alpha1.Tenant) {
				x.Spec.Jurisdiction.DR = "nl"
			}),
			plane:      "fr",
			wantAction: ActionReject,
			wantCode:   CodeDROutsideJurisdiction,
		},
		{
			name: "regulated tenant may not enable cross-border reads",
			tenant: tenant("team-leaky", func(x *v1alpha1.Tenant) {
				x.Spec.Jurisdiction.CrossBorderReads = true
			}),
			plane:      "fr",
			wantAction: ActionReject,
			wantCode:   CodeCrossBorderReads,
		},
		{
			name: "telemetry leaving the plane is rejected",
			tenant: tenant("team-observed", func(x *v1alpha1.Tenant) {
				x.Spec.Observability.InPlane = boolPtr(false)
			}),
			plane:      "fr",
			wantAction: ActionReject,
			wantCode:   CodeTelemetryLeaves,
		},
		{
			name: "absent observability defaults to in-plane and is allowed",
			tenant: tenant("team-default", func(x *v1alpha1.Tenant) {
				x.Spec.Observability.InPlane = nil
			}),
			plane:      "fr",
			wantAction: ActionProject,
			wantCode:   CodeOK,
		},
		{
			name: "eu is not a jurisdiction",
			tenant: tenant("team-continental", func(x *v1alpha1.Tenant) {
				x.Spec.Jurisdiction.Primary = "eu"
			}),
			plane:      "fr",
			wantAction: ActionReject,
			wantCode:   CodeUnknownJurisdiction,
		},
		{
			name: "empty jurisdiction is rejected by every plane",
			tenant: tenant("team-nowhere", func(x *v1alpha1.Tenant) {
				x.Spec.Jurisdiction.Primary = ""
			}),
			plane:      "nl",
			wantAction: ActionReject,
			wantCode:   CodeMissingJurisdiction,
		},
		{
			name: "unknown data class is rejected",
			tenant: tenant("team-mystery", func(x *v1alpha1.Tenant) {
				x.Spec.DataClass = "top-secret"
			}),
			plane:      "fr",
			wantAction: ActionReject,
			wantCode:   CodeUnknownDataClass,
		},
		{
			name:       "an agent that does not know its plane refuses to act",
			tenant:     tenant("team-data-platform", nil),
			plane:      "",
			wantAction: ActionReject,
			wantCode:   CodeNoPlaneIdentity,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := Decide(tc.tenant, tc.plane, known)
			if got.Action != tc.wantAction {
				t.Errorf("action = %q, want %q (message: %s)", got.Action, tc.wantAction, got.Message)
			}
			if got.Code != tc.wantCode {
				t.Errorf("code = %q, want %q", got.Code, tc.wantCode)
			}
		})
	}
}

// TestJurisdictionLabelComesFromPlaneNotTenant guards the single most
// important property in this package.
//
// The residency policies compare a namespace label against the plane's own
// identity. If the agent sourced that label from the Tenant instead of from
// the plane, a tampered git mirror could supply a Tenant whose jurisdiction
// matched the wrong plane, the agent would write it, and the policy would
// compare the forged value and admit the workload.
//
// The label must always be the plane's own jurisdiction.
func TestJurisdictionLabelComesFromPlaneNotTenant(t *testing.T) {
	// A tenant that claims fr, evaluated by the fr plane: the only path on
	// which a label is written at all.
	d := Decide(tenant("team-data-platform", nil), "fr", known)
	if d.Action != ActionProject {
		t.Fatalf("expected Project, got %q", d.Action)
	}
	if got := d.Labels[v1alpha1.JurisdictionLabel]; got != "fr" {
		t.Fatalf("label = %q, want %q", got, "fr")
	}

	// Now the attack: every plane evaluates every tenant in the repo. Assert
	// that no plane ever writes a label other than its own jurisdiction, for
	// any tenant, including malformed ones.
	for _, plane := range known {
		for _, primary := range []string{"fr", "nl", "pl", "eu", "", "de"} {
			for _, class := range []string{
				v1alpha1.DataClassRegulated,
				v1alpha1.DataClassPublic,
				"bogus",
			} {
				tn := tenant("t", func(x *v1alpha1.Tenant) {
					x.Spec.Jurisdiction.Primary = primary
					x.Spec.Jurisdiction.DR = primary
					x.Spec.DataClass = class
				})
				d := Decide(tn, plane, known)
				label, written := d.Labels[v1alpha1.JurisdictionLabel]
				if !written {
					continue // Skip or Reject: nothing is written, which is fine
				}
				if label != plane {
					t.Fatalf("plane %q wrote jurisdiction label %q for tenant claiming %q/%q -- "+
						"the label must always be the plane's own identity",
						plane, label, primary, class)
				}
			}
		}
	}
}

// A Skip or Reject must never carry labels: a half-applied decision would
// leave a namespace labelled without the controller having approved it.
func TestNonProjectDecisionsCarryNoLabels(t *testing.T) {
	for _, d := range []Decision{
		Decide(tenant("x", nil), "nl", known),
		Decide(tenant("x", func(t *v1alpha1.Tenant) { t.Spec.Jurisdiction.DR = "nl" }), "fr", known),
		Decide(tenant("x", nil), "", known),
	} {
		if d.Action == ActionProject {
			continue
		}
		if len(d.Labels) != 0 {
			t.Errorf("%s decision carried labels %v", d.Action, d.Labels)
		}
		if d.Namespace != "" {
			t.Errorf("%s decision named a namespace %q", d.Action, d.Namespace)
		}
	}
}

func TestMessagesAreActionable(t *testing.T) {
	d := Decide(tenant("x", func(t *v1alpha1.Tenant) { t.Spec.Jurisdiction.DR = "nl" }), "fr", known)
	for _, want := range []string{"nl", "fr", "EU is not sufficient"} {
		if !strings.Contains(d.Message, want) {
			t.Errorf("message %q does not mention %q", d.Message, want)
		}
	}
}

func TestNamespaceForMatchesTerraform(t *testing.T) {
	// Must match kubernetes_namespace.vcluster in infra/modules/vcluster-fleet,
	// or the agent creates duplicates beside the ones Terraform bootstrapped.
	if got := NamespaceFor("team-data-platform"); got != "vcluster-team-data-platform" {
		t.Errorf("NamespaceFor = %q", got)
	}
}
