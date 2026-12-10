package host

import (
	cerrdefs "github.com/containerd/errdefs"
)

func isNotFound(err error) bool { return err != nil && cerrdefs.IsNotFound(err) }

// isNotModified: the container was already stopped.
func isNotModified(err error) bool { return err != nil && cerrdefs.IsNotModified(err) }
