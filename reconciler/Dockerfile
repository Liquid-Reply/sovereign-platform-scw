# The base image's Go version MUST be >= the `go` directive in go.mod.
#
# Inside the official image GOTOOLCHAIN defaults to `local`, so Go will NOT
# silently fetch a newer toolchain the way it does on a developer machine with
# GOTOOLCHAIN=auto. A mismatch therefore builds fine locally and fails only in
# the image, with:
#
#   go: go.mod requires go >= 1.26.0 (running go 1.24.13; GOTOOLCHAIN=local)
#
# The go directive is driven by the k8s.io/* libraries, which move it forward
# on their own schedule. .github/workflows/audit.yml asserts the two agree.
# --platform=$BUILDPLATFORM keeps the compiler running natively while GOARCH
# decides what it emits. Without it, `docker build` on an arm64 laptop produces
# an arm64 binary, which runs fine in local kind (whose nodes are containers on
# the same machine) and dies on a Kapsule node with:
#
#   exec /reconciler: exec format error
#
# The local demo cannot catch that, so it is encoded here rather than left to
# whoever builds the image.
FROM --platform=$BUILDPLATFORM golang:1.26 AS build
ARG TARGETOS
ARG TARGETARCH
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY api/ api/
COPY cmd/ cmd/
COPY internal/ internal/
RUN CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH:-amd64} \
    go build -trimpath -ldflags="-s -w" -o /out/reconciler ./cmd

# Built per plane, or mirrored into each plane's registry -- see
# DEGRADATION.md: an image that can only be pulled from outside the boundary
# is a dependency that ends at the next node replacement.
FROM gcr.io/distroless/static:nonroot
WORKDIR /
COPY --from=build /out/reconciler /reconciler
USER 65532:65532
ENTRYPOINT ["/reconciler"]
