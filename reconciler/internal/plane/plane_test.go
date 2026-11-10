package plane

import (
	"context"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func clientWith(data map[string]string) *fake.ClientBuilder {
	s := runtime.NewScheme()
	_ = corev1.AddToScheme(s)
	objs := []runtime.Object{}
	if data != nil {
		objs = append(objs, &corev1.ConfigMap{
			ObjectMeta: metav1.ObjectMeta{Name: ConfigMapName, Namespace: ConfigMapNamespace},
			Data:       data,
		})
	}
	return fake.NewClientBuilder().WithScheme(s).WithRuntimeObjects(objs...)
}

func TestReadHappyPath(t *testing.T) {
	c := clientWith(map[string]string{
		"jurisdiction":          "fr",
		"region":                "fr-par",
		"regulator":             "ANSSI",
		"allowedStorageClasses": "scw-bssd, scw-bssd-retain",
		"allowedSecretStores":   "eso-fr",
	}).Build()

	id, err := Read(context.Background(), c)
	if err != nil {
		t.Fatalf("Read: %v", err)
	}
	if id.Jurisdiction != "fr" || id.Region != "fr-par" || id.Regulator != "ANSSI" {
		t.Errorf("unexpected identity: %+v", id)
	}
	if len(id.AllowedStorageClasses) != 2 || id.AllowedStorageClasses[1] != "scw-bssd-retain" {
		t.Errorf("storage classes not split/trimmed: %q", id.AllowedStorageClasses)
	}
}

func TestReadFailsClosed(t *testing.T) {
	cases := []struct {
		name string
		data map[string]string
		want string
	}{
		{"missing configmap", nil, "reading kube-system/plane-identity"},
		{"no jurisdiction key", map[string]string{"region": "fr-par"}, "refusing to run rather than guess"},
		{"empty jurisdiction", map[string]string{"jurisdiction": "  "}, "refusing to run rather than guess"},
		{"eu is not a jurisdiction", map[string]string{"jurisdiction": "eu"}, "not a jurisdiction but a group"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Read(context.Background(), clientWith(tc.data).Build())
			if err == nil {
				t.Fatal("expected an error, got nil")
			}
			if !strings.Contains(err.Error(), tc.want) {
				t.Errorf("error %q does not contain %q", err, tc.want)
			}
		})
	}
}
