package reconcile

import (
	"os"
	"path/filepath"
	"regexp"
	"testing"

	"sigs.k8s.io/yaml"
)

// The reasons the controller writes must satisfy the CRD's own regex. This is
// enforced only by the API server at write time, so without this test a
// malformed reason surfaces as a status update that quietly fails in a log line
// nobody reads -- the tenant then shows no verdict at all, which is the one
// outcome an auditor must never see.
//
// The pattern is read FROM the CRD rather than copied, so editing one without
// the other fails here instead of in a cluster.
func TestEveryReasonMatchesTheCRDPattern(t *testing.T) {
	pattern := conditionReasonPattern(t)
	re, err := regexp.Compile(pattern)
	if err != nil {
		t.Fatalf("CRD reason pattern does not compile: %v", err)
	}

	codes := []string{
		CodeOK,
		CodeNotThisJurisdiction,
		CodeNoPlaneIdentity,
		CodeMissingJurisdiction,
		CodeUnknownJurisdiction,
		CodeUnknownDataClass,
		CodeDROutsideJurisdiction,
		CodeCrossBorderReads,
		CodeTelemetryLeaves,
		// Not a Decide code: the controller invents this one when the
		// namespace write fails.
		"ProjectionFailed",
	}
	for _, c := range codes {
		got := sanitiseReason(c)
		if got == "" {
			t.Errorf("sanitiseReason(%q) is empty", c)
			continue
		}
		if !re.MatchString(got) {
			t.Errorf("sanitiseReason(%q) = %q, which the API server rejects (pattern %s)",
				c, got, pattern)
		}
	}

	// The degenerate input must still produce something writable.
	if got := sanitiseReason(""); !re.MatchString(got) {
		t.Errorf("sanitiseReason(\"\") = %q, which the API server rejects", got)
	}
}

// The STATUS column of `kubectl get tenants` shows these strings verbatim, so
// pin them. Normalisation used to lowercase everything after the first letter,
// which turned the already-conventional NotThisJurisdiction into
// Notthisjurisdiction.
func TestReasonsAreReadable(t *testing.T) {
	want := map[string]string{
		CodeOK:                    "Projected",
		CodeNotThisJurisdiction:   "NotThisJurisdiction",
		CodeNoPlaneIdentity:       "NoPlaneIdentity",
		CodeMissingJurisdiction:   "MissingJurisdiction",
		CodeUnknownJurisdiction:   "UnknownJurisdiction",
		CodeUnknownDataClass:      "UnknownDataclass",
		CodeDROutsideJurisdiction: "DrOutsideJurisdiction",
		CodeCrossBorderReads:      "CrossBorderReadsOnRegulated",
		CodeTelemetryLeaves:       "TelemetryLeavesPlane",
		"ProjectionFailed":        "ProjectionFailed",
	}
	for code, exp := range want {
		if got := sanitiseReason(code); got != exp {
			t.Errorf("sanitiseReason(%q) = %q, want %q", code, got, exp)
		}
	}
}

// observedGeneration per condition must be declared in the CRD. It was not, and
// a CRD prunes undeclared fields without erroring: the write succeeded and the
// field vanished.
func TestConditionSchemaDeclaresObservedGeneration(t *testing.T) {
	props := conditionItemProperties(t)
	for _, f := range []string{"type", "status", "reason", "message", "lastTransitionTime", "observedGeneration"} {
		if _, ok := props[f]; !ok {
			t.Errorf("CRD condition schema omits %q; the API server will silently prune it", f)
		}
	}
}

func crdPath(t *testing.T) string {
	t.Helper()
	p := filepath.Join("..", "..", "..", "crds", "tenant.yaml")
	if _, err := os.Stat(p); err != nil {
		t.Fatalf("cannot find the Tenant CRD at %s: %v", p, err)
	}
	return p
}

func conditionItemProperties(t *testing.T) map[string]any {
	t.Helper()
	raw, err := os.ReadFile(crdPath(t))
	if err != nil {
		t.Fatalf("reading CRD: %v", err)
	}
	var doc map[string]any
	if err := yaml.Unmarshal(raw, &doc); err != nil {
		t.Fatalf("parsing CRD: %v", err)
	}
	node := doc
	for _, step := range []string{"spec"} {
		node = child(t, node, step)
	}
	versions, ok := node["versions"].([]any)
	if !ok || len(versions) == 0 {
		t.Fatal("CRD has no versions")
	}
	v, ok := versions[0].(map[string]any)
	if !ok {
		t.Fatal("CRD version is not an object")
	}
	for _, step := range []string{"schema", "openAPIV3Schema", "properties", "status", "properties", "conditions", "items", "properties"} {
		v = child(t, v, step)
	}
	return v
}

func conditionReasonPattern(t *testing.T) string {
	t.Helper()
	reason, ok := conditionItemProperties(t)["reason"].(map[string]any)
	if !ok {
		t.Fatal("CRD condition schema has no reason property")
	}
	pattern, ok := reason["pattern"].(string)
	if !ok {
		t.Fatal("CRD condition reason has no pattern; the API server would accept anything")
	}
	return pattern
}

func child(t *testing.T, m map[string]any, key string) map[string]any {
	t.Helper()
	next, ok := m[key].(map[string]any)
	if !ok {
		t.Fatalf("CRD path element %q missing or not an object", key)
	}
	return next
}
