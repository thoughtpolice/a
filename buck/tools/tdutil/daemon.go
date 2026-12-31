// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

package main

import (
	"context"
	"fmt"
	"io"
)

// stopCheckoutDaemon stops buck2 serving a materialized checkout, before the
// checkout is removed. Which daemon that is depends on the checkout: buck2
// serves one configured like the working copy from the working copy's daemon
// ([buck2] share_daemon), and gives any other a daemon of its own. `buck2 kill`
// is right for both, as it stops a shared daemon's work for this checkout
// alone. A failure is reported rather than returned, since the targets are
// still right.
func stopCheckoutDaemon(ctx context.Context, runner processRunner, checkout, buck string, stderr io.Writer) {
	result, err := runner.run(ctx, commandSpec{path: buck, args: []string{"kill"}, dir: checkout})
	if err == nil {
		err = ensureBuckProcessSuccess("buck2 kill", result)
	}
	if err != nil {
		_, _ = fmt.Fprintf(stderr, "tdutil: warning: stopping the buck2 daemon of %s: %v\n", checkout, err)
	}
}
