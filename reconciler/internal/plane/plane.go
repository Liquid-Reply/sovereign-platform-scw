// Package plane reads this cluster's own statement of which jurisdiction it
// sits in.
//
// This is the right-hand side of every residency comparison. It is read from
// the cluster, never from a Tenant and never from a flag an operator can set
// at deploy time, because the whole design rests on it being hard to lie about.
package plane

import (
	"context"
	"fmt"
	"strings"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// ConfigMapName is the ConfigMap the data-plane Terraform module writes.
const ConfigMapName = "plane-identity"

// ConfigMapNamespace is where it lives.
const ConfigMapNamespace = "kube-system"

// Identity is what a plane says about itself.
type Identity struct {
	Jurisdiction          string
	Region                string
	Regulator             string
	AllowedStorageClasses []string
	AllowedSecretStores   []string
}

// Read loads the plane identity from the cluster.
//
// A missing or empty jurisdiction is returned as an error rather than as an
// empty Identity that callers might treat as "unknown, carry on". An agent
// that cannot establish where it is standing must not project anything.
func Read(ctx context.Context, c client.Reader) (Identity, error) {
	var cm corev1.ConfigMap
	key := types.NamespacedName{Name: ConfigMapName, Namespace: ConfigMapNamespace}
	if err := c.Get(ctx, key, &cm); err != nil {
		return Identity{}, fmt.Errorf("reading %s/%s: %w", ConfigMapNamespace, ConfigMapName, err)
	}

	id := Identity{
		Jurisdiction:          strings.TrimSpace(cm.Data["jurisdiction"]),
		Region:                strings.TrimSpace(cm.Data["region"]),
		Regulator:             strings.TrimSpace(cm.Data["regulator"]),
		AllowedStorageClasses: splitList(cm.Data["allowedStorageClasses"]),
		AllowedSecretStores:   splitList(cm.Data["allowedSecretStores"]),
	}

	if id.Jurisdiction == "" {
		return Identity{}, fmt.Errorf(
			"%s/%s has no 'jurisdiction' key; refusing to run rather than guess",
			ConfigMapNamespace, ConfigMapName)
	}
	if id.Jurisdiction == "eu" {
		return Identity{}, fmt.Errorf(
			"%s/%s declares jurisdiction 'eu', which is not a jurisdiction but a group of them",
			ConfigMapNamespace, ConfigMapName)
	}

	return id, nil
}

func splitList(s string) []string {
	if strings.TrimSpace(s) == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
