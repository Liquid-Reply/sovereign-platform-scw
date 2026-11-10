package main

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"sigs.k8s.io/controller-runtime/pkg/manager"
)

// The readiness gate must be sorted into the manager's non-leader-election
// group, and that is decided purely by whether it implements
// LeaderElectionRunnable with a false answer. controller-runtime's
// runnables.Add sends anything else -- including a plain manager.RunnableFunc --
// to the leader-election group by default.
//
// Getting this wrong deadlocks rolling updates and nothing else: the new pod
// waits for a lease the old pod only releases once the new pod is Ready. A
// fresh install is unaffected, so no local demo can catch it. Hence a test.
func TestReadinessGateRunsWithoutTheLease(t *testing.T) {
	var synced atomic.Bool
	gate := &readyAfterCacheSync{synced: &synced}

	// Compile-time: the manager must be able to see the answer at all. If this
	// stops implementing the interface, Add() falls through to the default
	// branch and the deadlock is back.
	var runnable manager.LeaderElectionRunnable = gate

	if runnable.NeedLeaderElection() {
		t.Fatal("the readiness gate requires the lease; a rolling update will deadlock " +
			"because the new pod cannot report Ready until the old pod releases it")
	}
}

func TestReadinessGateFlipsOnStart(t *testing.T) {
	var synced atomic.Bool
	gate := &readyAfterCacheSync{synced: &synced}

	if synced.Load() {
		t.Fatal("gate reports synced before Start; readiness would be meaningless")
	}

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- gate.Start(ctx) }()

	deadline := time.After(2 * time.Second)
	for !synced.Load() {
		select {
		case <-deadline:
			t.Fatal("Start did not mark the gate synced")
		default:
			time.Sleep(time.Millisecond)
		}
	}

	// It must hold the slot until shutdown: returning early would make the
	// manager treat the runnable as finished.
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Start returned %v on shutdown, want nil", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Start did not return after the context was cancelled")
	}
}
