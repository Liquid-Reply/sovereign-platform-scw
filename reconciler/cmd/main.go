// Command sovereignty-reconciler projects tenant jurisdiction onto namespaces
// inside ONE data plane.
//
// It runs in the plane it serves. It never connects to another cluster and it
// holds no credentials for one. Tenant objects arrive in this cluster via a
// pull-based GitOps agent (Flux), so the control plane opens no inbound
// connection and stores no admin credential for this plane.
//
// That is a deliberate rejection of the obvious design. A central operator
// holding a kubeconfig per jurisdiction is less code and the usual pattern --
// and it makes "can anyone outside the boundary reach an admin credential?"
// answer yes, for every jurisdiction at once.
package main

import (
	"context"
	"errors"
	"flag"
	"net/http"
	"os"
	"strings"
	"sync/atomic"

	"github.com/go-logr/logr"

	"k8s.io/apimachinery/pkg/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/healthz"
	"sigs.k8s.io/controller-runtime/pkg/log/zap"
	metricsserver "sigs.k8s.io/controller-runtime/pkg/metrics/server"

	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/api/v1alpha1"
	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/internal/plane"
	"github.com/REPLACE-ME/sovereign-platform-scw/reconciler/internal/reconcile"
)

var scheme = runtime.NewScheme()

func init() {
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		panic(err)
	}
	if err := v1alpha1.AddToScheme(scheme); err != nil {
		panic(err)
	}
}

func main() {
	var (
		metricsAddr string
		probeAddr   string
		knownRaw    string
		leaderElect bool
	)
	flag.StringVar(&metricsAddr, "metrics-bind-address", ":8080", "metrics endpoint")
	flag.StringVar(&probeAddr, "health-probe-bind-address", ":8081", "health probe endpoint")
	flag.StringVar(&knownRaw, "known-jurisdictions", "fr,nl,pl",
		"comma-separated member states the platform recognises. 'eu' is not valid.")
	flag.BoolVar(&leaderElect, "leader-elect", false, "enable leader election")

	opts := zap.Options{Development: false}
	opts.BindFlags(flag.CommandLine)
	flag.Parse()

	ctrl.SetLogger(zap.New(zap.UseFlagOptions(&opts)))
	log := ctrl.Log.WithName("setup")

	known := splitAndTrim(knownRaw)
	for _, j := range known {
		if j == "eu" {
			log.Error(nil, "'eu' is not a jurisdiction; it is a group of them. Refusing to start.")
			os.Exit(1)
		}
	}

	// One signal handler for the whole process: SetupSignalHandler panics if
	// called twice.
	ctx := ctrl.SetupSignalHandler()

	cfg := ctrl.GetConfigOrDie()

	// Establish this plane's identity BEFORE starting the manager. Coming up
	// without knowing where we are would mean projecting labels we cannot
	// justify, so this is a hard startup failure, not a warning.
	//
	// A plain client, not a second manager: the manager's cache is not running
	// yet and this is a single read.
	bootstrap, err := client.New(cfg, client.Options{Scheme: scheme})
	if err != nil {
		log.Error(err, "creating bootstrap client")
		os.Exit(1)
	}
	id, err := plane.Read(ctx, bootstrap)
	if err != nil {
		log.Error(err, "cannot establish this plane's jurisdiction")
		os.Exit(1)
	}
	log.Info("plane identity established",
		"jurisdiction", id.Jurisdiction, "region", id.Region, "regulator", id.Regulator,
		"knownJurisdictions", known)

	mgr, err := ctrl.NewManager(cfg, ctrl.Options{
		Scheme:                 scheme,
		Metrics:                metricsserver.Options{BindAddress: metricsAddr},
		HealthProbeBindAddress: probeAddr,
		LeaderElection:         leaderElect,
		LeaderElectionID:       "sovereignty-reconciler.liquidreply.io",
	})
	if err != nil {
		log.Error(err, "creating manager")
		os.Exit(1)
	}

	if err := (&reconcile.TenantReconciler{
		Client: mgr.GetClient(),
		Known:  known,
	}).SetupWithManager(mgr); err != nil {
		log.Error(err, "creating controller")
		os.Exit(1)
	}

	// Liveness is "the process is up". healthz.Ping is the honest answer: a
	// liveness probe that fails while the agent is waiting for something
	// external would get it killed and restarted to no purpose.
	if err := mgr.AddHealthzCheck("healthz", healthz.Ping); err != nil {
		log.Error(err, "adding health check")
		os.Exit(1)
	}

	// Readiness must mean "watching Tenants", not "the HTTP server is up".
	//
	// healthz.Ping here was a lie with consequences. controller-runtime starts
	// the probe server BEFORE the caches (it has to -- a conversion webhook
	// would otherwise deadlock against its own cache), so a Ping readyz reports
	// Ready while the Tenant informer is failing. Observed on the first
	// Scaleway plane: the Tenant CRD had not been applied yet, the agent logged
	//
	//   if kind is a CRD, it should be installed before calling Start
	//
	// every ten seconds and restarted twice, and the pod read 1/1 Running the
	// whole time. Terraform's wait_for_rollout believed it and the apply
	// reported success over an agent that was projecting nothing.
	//
	// informersSynced is flipped by a Runnable that the manager starts only
	// after the caches have synced -- so reaching it IS the evidence, rather
	// than a timer or a guess.
	//
	// It MUST declare NeedLeaderElection() == false. controller-runtime sorts
	// runnables in runnables.Add, and the default branch for anything that does
	// not implement LeaderElectionRunnable is `r.LeaderElection.Add` -- so a
	// plain manager.RunnableFunc here would only run after the lease is
	// acquired. On a rolling update that deadlocks: the new pod cannot get the
	// lease until the old pod exits, the old pod does not exit until the new pod
	// is Ready, and the new pod is not Ready until the gate runs. Measured on
	// the FR plane -- the new pod sat at 0/1 for 19 minutes while the old one
	// kept the lease and kept working.
	//
	// It cannot happen on a fresh install, only on an upgrade, so a local demo
	// that only ever installs will never show it.
	var informersSynced atomic.Bool
	if err := mgr.Add(&readyAfterCacheSync{synced: &informersSynced, log: log}); err != nil {
		log.Error(err, "adding readiness gate")
		os.Exit(1)
	}
	if err := mgr.AddReadyzCheck("informers-synced", func(_ *http.Request) error {
		if !informersSynced.Load() {
			return errors.New("informers have not synced: is the Tenant CRD installed?")
		}
		return nil
	}); err != nil {
		log.Error(err, "adding ready check")
		os.Exit(1)
	}

	log.Info("starting", "plane", id.Jurisdiction)
	if err := mgr.Start(ctx); err != nil {
		log.Error(err, "manager exited")
		os.Exit(1)
	}
}

// readyAfterCacheSync flips a flag once the manager's caches have synced, and
// runs on every replica rather than only the leader. See the comment at its
// registration for why that matters.
type readyAfterCacheSync struct {
	synced *atomic.Bool
	log    logr.Logger
}

func (r *readyAfterCacheSync) Start(ctx context.Context) error {
	r.synced.Store(true)
	r.log.Info("informers synced; reporting ready")
	<-ctx.Done()
	return nil
}

// NeedLeaderElection is false on purpose: readiness must not wait for a lease
// that a healthy predecessor is still holding.
func (r *readyAfterCacheSync) NeedLeaderElection() bool { return false }

func splitAndTrim(s string) []string {
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
