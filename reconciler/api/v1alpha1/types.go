// Package v1alpha1 contains the Tenant API that crds/tenant.yaml describes.
//
// The types are hand-written, including DeepCopy, so the repo has no
// controller-gen or kubebuilder build dependency. If this grows, switch to
// codegen; for six fields it is not worth the toolchain.
package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
)

// GroupName must match crds/tenant.yaml. Change both together.
const GroupName = "sovereignty.liquidreply.io"

// LabelPrefix is the domain used for sovereignty labels. It must match
// label_prefix in the Terraform modules and the JMESPath expressions in
// policies/.
const LabelPrefix = GroupName

// JurisdictionLabel is the label the policies compare against the plane's own
// identity. It is a security boundary: policies/residency-label-integrity.yaml
// permits only this controller's ServiceAccount to write it.
const JurisdictionLabel = LabelPrefix + "/jurisdiction"

// TenantLabel records which tenant a namespace belongs to.
const TenantLabel = LabelPrefix + "/tenant"

// ManagedByLabel marks namespaces this controller owns.
const ManagedByLabel = LabelPrefix + "/managed-by"

// ManagedByValue is what this controller writes into ManagedByLabel.
const ManagedByValue = "sovereignty-reconciler"

// Data classes.
const (
	DataClassRegulated = "regulated"
	DataClassInternal  = "internal"
	DataClassPublic    = "public"
)

var (
	// GroupVersion is the group-version for the Tenant API.
	GroupVersion = schema.GroupVersion{Group: GroupName, Version: "v1alpha1"}

	// SchemeBuilder registers the Tenant types.
	SchemeBuilder = runtime.NewSchemeBuilder(addKnownTypes)

	// AddToScheme adds the Tenant types to a scheme.
	AddToScheme = SchemeBuilder.AddToScheme
)

func addKnownTypes(s *runtime.Scheme) error {
	s.AddKnownTypes(GroupVersion, &Tenant{}, &TenantList{})
	metav1.AddToGroupVersion(s, GroupVersion)
	return nil
}

// Jurisdiction is member-state granular on purpose. "eu" is not a valid value:
// it is not a jurisdiction, it is a group of them.
type Jurisdiction struct {
	// Primary is the member state whose law governs this tenant's data.
	Primary string `json:"primary"`

	// DR is the member state permitted to hold disaster-recovery copies.
	DR string `json:"dr,omitempty"`

	// CrossBorderReads permits reading data originating in another
	// jurisdiction. Must be false for regulated tenants.
	CrossBorderReads bool `json:"crossBorderReads,omitempty"`
}

// Observability controls where this tenant's telemetry goes.
type Observability struct {
	// InPlane keeps telemetry inside the data plane. Pointer so that an
	// explicit false is distinguishable from an absent field -- conflating the
	// two is how a telemetry-leaking tenant comes to look compliant.
	InPlane *bool `json:"inPlane,omitempty"`
}

// TenantSpec is the desired state of a Tenant.
type TenantSpec struct {
	TenancyTier   string        `json:"tenancyTier,omitempty"`
	Jurisdiction  Jurisdiction  `json:"jurisdiction"`
	Observability Observability `json:"observability,omitempty"`
	DataClass     string        `json:"dataClass"`
}

// TelemetryInPlane reports whether telemetry stays in the plane, defaulting to
// true only when the field is genuinely absent.
func (s TenantSpec) TelemetryInPlane() bool {
	if s.Observability.InPlane == nil {
		return true
	}
	return *s.Observability.InPlane
}

// TenantStatus is the observed state of a Tenant, as seen by one plane.
type TenantStatus struct {
	// ProjectedJurisdiction is the label value this controller last wrote.
	ProjectedJurisdiction string `json:"projectedJurisdiction,omitempty"`

	ObservedGeneration int64              `json:"observedGeneration,omitempty"`
	Conditions         []metav1.Condition `json:"conditions,omitempty"`
}

// Tenant carries a tenant's jurisdiction as a first-class field.
type Tenant struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   TenantSpec   `json:"spec,omitempty"`
	Status TenantStatus `json:"status,omitempty"`
}

// TenantList is a list of Tenants.
type TenantList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []Tenant `json:"items"`
}

// --- deepcopy, hand-written ------------------------------------------------

// DeepCopyInto copies the receiver into out.
func (in *Jurisdiction) DeepCopyInto(out *Jurisdiction) { *out = *in }

// DeepCopyInto copies the receiver into out.
func (in *Observability) DeepCopyInto(out *Observability) {
	*out = *in
	if in.InPlane != nil {
		v := *in.InPlane
		out.InPlane = &v
	}
}

// DeepCopyInto copies the receiver into out.
func (in *TenantSpec) DeepCopyInto(out *TenantSpec) {
	*out = *in
	in.Jurisdiction.DeepCopyInto(&out.Jurisdiction)
	in.Observability.DeepCopyInto(&out.Observability)
}

// DeepCopyInto copies the receiver into out.
func (in *TenantStatus) DeepCopyInto(out *TenantStatus) {
	*out = *in
	if in.Conditions != nil {
		out.Conditions = make([]metav1.Condition, len(in.Conditions))
		for i := range in.Conditions {
			out.Conditions[i] = *in.Conditions[i].DeepCopy()
		}
	}
}

// DeepCopyInto copies the receiver into out.
func (in *Tenant) DeepCopyInto(out *Tenant) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ObjectMeta.DeepCopyInto(&out.ObjectMeta)
	in.Spec.DeepCopyInto(&out.Spec)
	in.Status.DeepCopyInto(&out.Status)
}

// DeepCopy returns a deep copy of the receiver.
func (in *Tenant) DeepCopy() *Tenant {
	if in == nil {
		return nil
	}
	out := new(Tenant)
	in.DeepCopyInto(out)
	return out
}

// DeepCopyObject returns a deep copy as a runtime.Object.
func (in *Tenant) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}

// DeepCopyInto copies the receiver into out.
func (in *TenantList) DeepCopyInto(out *TenantList) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ListMeta.DeepCopyInto(&out.ListMeta)
	if in.Items != nil {
		out.Items = make([]Tenant, len(in.Items))
		for i := range in.Items {
			in.Items[i].DeepCopyInto(&out.Items[i])
		}
	}
}

// DeepCopy returns a deep copy of the receiver.
func (in *TenantList) DeepCopy() *TenantList {
	if in == nil {
		return nil
	}
	out := new(TenantList)
	in.DeepCopyInto(out)
	return out
}

// DeepCopyObject returns a deep copy as a runtime.Object.
func (in *TenantList) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}
