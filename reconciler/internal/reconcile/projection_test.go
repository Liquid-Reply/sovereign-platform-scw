package reconcile

import (
	"context"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/client/interceptor"

	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/api/v1alpha1"
)

// The "projected jurisdiction" log line is the record of who wrote the label,
// and the namespace watch depends on a reconcile of an already-correct
// namespace being a no-op: strip the label, the agent re-adds it, the re-add
// wakes it once more, and that second pass must write nothing. On a live plane
// it wrote nothing but logged "projected" anyway. These tests pin both halves:
// the write count, and the flag the log line is keyed on.

// writes counts the calls that would reach the API server.
type writes struct{ create, patch, update, status int }

func fakeClient(t *testing.T, w *writes, objs ...client.Object) client.Client {
	t.Helper()
	s := runtime.NewScheme()
	if err := corev1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	if err := v1alpha1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	return fake.NewClientBuilder().
		WithScheme(s).
		WithObjects(objs...).
		WithStatusSubresource(&v1alpha1.Tenant{}).
		WithInterceptorFuncs(interceptor.Funcs{
			Create: func(ctx context.Context, c client.WithWatch, o client.Object, opts ...client.CreateOption) error {
				w.create++
				return c.Create(ctx, o, opts...)
			},
			Patch: func(ctx context.Context, c client.WithWatch, o client.Object, p client.Patch, opts ...client.PatchOption) error {
				w.patch++
				return c.Patch(ctx, o, p, opts...)
			},
			Update: func(ctx context.Context, c client.WithWatch, o client.Object, opts ...client.UpdateOption) error {
				w.update++
				return c.Update(ctx, o, opts...)
			},
			SubResourceUpdate: func(ctx context.Context, c client.Client, sub string, o client.Object, opts ...client.SubResourceUpdateOption) error {
				w.status++
				return c.SubResource(sub).Update(ctx, o, opts...)
			},
		}).
		Build()
}

func projectDecision() Decision {
	return Decision{
		Action:    ActionProject,
		Code:      CodeOK,
		Namespace: "vcluster-team-data-platform",
		Labels: map[string]string{
			v1alpha1.JurisdictionLabel: "fr",
		},
	}
}

func TestEnsureNamespaceReportsWhetherItWrote(t *testing.T) {
	d := projectDecision()

	for _, tc := range []struct {
		name      string
		existing  *corev1.Namespace // nil: absent
		wantWrote bool
		want      writes
	}{
		{
			name:      "absent namespace is created",
			wantWrote: true,
			want:      writes{create: 1},
		},
		{
			name: "missing label is patched",
			existing: &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{
				Name: d.Namespace,
			}},
			wantWrote: true,
			want:      writes{patch: 1},
		},
		{
			name: "wrong label is patched",
			existing: &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{
				Name:   d.Namespace,
				Labels: map[string]string{v1alpha1.JurisdictionLabel: "nl"},
			}},
			wantWrote: true,
			want:      writes{patch: 1},
		},
		{
			name: "already-correct namespace is left alone",
			existing: &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{
				Name:   d.Namespace,
				Labels: map[string]string{v1alpha1.JurisdictionLabel: "fr", "unrelated": "kept"},
			}},
			wantWrote: false,
			want:      writes{},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var w writes
			var objs []client.Object
			if tc.existing != nil {
				objs = append(objs, tc.existing)
			}
			r := &TenantReconciler{Client: fakeClient(t, &w, objs...)}

			wrote, err := r.ensureNamespace(context.Background(), d)
			if err != nil {
				t.Fatal(err)
			}
			if wrote != tc.wantWrote {
				t.Errorf("wrote = %v, want %v", wrote, tc.wantWrote)
			}
			if w != tc.want {
				t.Errorf("API writes = %+v, want %+v", w, tc.want)
			}
		})
	}
}

// Running the same projection twice is the strip-then-re-add sequence in
// miniature: the first pass writes, the second must not.
func TestSecondProjectionWritesNothing(t *testing.T) {
	var w writes
	r := &TenantReconciler{Client: fakeClient(t, &w)}
	d := projectDecision()

	if wrote, err := r.ensureNamespace(context.Background(), d); err != nil || !wrote {
		t.Fatalf("first pass: wrote=%v err=%v, want a write", wrote, err)
	}
	before := w
	if wrote, err := r.ensureNamespace(context.Background(), d); err != nil || wrote {
		t.Fatalf("second pass: wrote=%v err=%v, want no write", wrote, err)
	}
	if w != before {
		t.Errorf("second pass made API writes: %+v -> %+v", before, w)
	}
}

// The status path gets the same treatment: an unchanged verdict on an
// unchanged Tenant is not written again.
func TestUnchangedConditionIsNotRewritten(t *testing.T) {
	tenant := &v1alpha1.Tenant{ObjectMeta: metav1.ObjectMeta{Name: "team-data-platform", Generation: 3}}
	var w writes
	c := fakeClient(t, &w, tenant)
	r := &TenantReconciler{Client: c}
	ctx := context.Background()

	var got v1alpha1.Tenant
	if err := c.Get(ctx, client.ObjectKeyFromObject(tenant), &got); err != nil {
		t.Fatal(err)
	}
	r.setCondition(ctx, &got, metav1.ConditionTrue, CodeOK, "projected", "fr")
	if w.status != 1 {
		t.Fatalf("first verdict: %d status writes, want 1", w.status)
	}

	if err := c.Get(ctx, client.ObjectKeyFromObject(tenant), &got); err != nil {
		t.Fatal(err)
	}
	r.setCondition(ctx, &got, metav1.ConditionTrue, CodeOK, "projected", "fr")
	if w.status != 1 {
		t.Errorf("same verdict again: %d status writes, want still 1", w.status)
	}

	// A new generation must be recorded even when the verdict is the same,
	// or observedGeneration would trail and the PASS would look stale.
	got.Generation = 4
	r.setCondition(ctx, &got, metav1.ConditionTrue, CodeOK, "projected", "fr")
	if w.status != 2 {
		t.Errorf("new generation: %d status writes, want 2", w.status)
	}
}
