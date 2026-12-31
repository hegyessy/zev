# Verify locally on Linux

Run these opt-in checks from the framework root on an Apple Silicon Mac with
Apple’s `container` 1.5 or newer installed, its system running, and Erlang/OTP 28
or newer available locally. They run in local Linux virtual machines; they do not
add hosted CI or publish images. The runner supports container 1.5 or newer
within major version 1. Host Erlang runs the orchestration script; the Linux
image supplies OTP 28 and rebar3 for the application checks. Check Apple's
[host requirements](https://github.com/apple/container) before installing it.
With Homebrew already installed, prepare the local runtime once:

```sh
brew install container
container system start --disable-kernel-install
container system kernel set --recommended
```

The second command starts the local service; the third downloads its recommended
Linux kernel. The check starts the builder as needed.
It uses 2 CPUs/2 GiB for builds and 2 CPUs/4 GiB for the test container;
allow additional memory for macOS and the runtime's VM overhead.

```sh
container --version
container system status
erl -noshell -eval 'io:format("~s~n", [erlang:system_info(otp_release)]), halt().'
escript scripts/test_containers --arch arm64
```

Expect OTP `28` or newer locally, then Linux EUnit and standalone distribution
checks followed by a generated production-image smoke check. The runner defaults
to `arm64`, uses the official `erlang:28.4.1` builder, and prints the selected
architecture and phase results. A failed phase returns a nonzero exit status.
The default standalone distribution check tests each package in a separate
consumer; it is not the full browser-backed distribution integration check.
Run the framework’s required `escript scripts/test_distribution --integration`
locally as well when changing scaffolding, packaging, or dependencies.

The verification image is separate from the app’s generated Dockerfile. It copies
a clean source context and builds Linux test dependencies there, rather than
mounting macOS `_build/` outputs into Linux. The production smoke check generates
an app from current source and builds its actual Dockerfile. A temporary
signed registry supplies packages built from current source, which
the build installs the way a user's app would. The
[developer guide](../site/priv/views/docs/docker.md) covers ordinary app builds.

The smoke check verifies the packaged app as a non-root user, its reachable
listener, runtime port setting, template and static/browser-script responses,
and orderly container termination. It does not replace a deployed application’s
browser, HTTPS, secret-management, or database backup checks. Review the runner’s
reported assertions before extending the list of claimed guarantees.

## Select the target architecture

`--arch arm64` runs Linux on the host’s native instruction set. It still has a
Linux kernel and container filesystem; macOS-native test results remain a
separate check. `--arch amd64` asks the local runtime to run an AMD64 Linux image:

```sh
escript scripts/test_containers --arch amd64
```

On Apple Silicon this requires the runtime’s translation support. Translation
can affect startup, timing, native tools, and system calls. Record it as a
translated Linux check, not evidence from native AMD64 hardware. Do not infer
AMD64 support from an ARM64 pass, or support for all Linux distributions from
this Debian-based image. Failed or unavailable translation is a limitation to
record, not a reason to report a passing architecture check.

### Experimental AMD64 translation

The default AMD64 probe can fail inside OTP before loading Ze'ev, with
`prim_tty` / `undef` followed by `nouser`. The
[OTP maintainer's diagnosis](https://github.com/erlang/otp/issues/10355#issuecomment-3510018425)
attributes this to unsupported userspace QEMU/Rosetta handling of executable
memory. For a bounded diagnostic, opt in explicitly from the framework root:

```sh
escript scripts/test_containers --arch amd64 --experimental-jit-single
```

This source-checkout option applies `+JMsingle true` to the startup probe, Linux
test processes, disposable app build, production foreground process, and RPC
commands (which run against the flagged production VM). OTP normally uses
separate writable and executable mappings for compiled code; the
[experimental flag](https://www.erlang.org/docs/28/apps/erts/erl_cmd.html)
uses one mapping that is both writable and executable. It is a diagnostic choice,
not a production default. The runner rejects the flag with `arm64`.

The app's generated Dockerfile and `vm.args` remain unchanged. The runner writes
a temporary alternate Dockerfile that sets `ERL_AFLAGS` only for its release-build
command; runtime and RPC flags are supplied explicitly to their container
commands. Retaining an image with `--keep-images` does not retain the runtime
override: starting that image normally still uses the ordinary VM defaults.

Expect a nonzero status on any failed phase. A startup-only pass is insufficient;
read all phase results through package checks, production build, HTTP/assets,
crypto/RPC and graceful shutdown. Even a complete pass is translated diagnostic
coverage, not an upstream-supported configuration or native AMD64 evidence.

### Native AMD64 verification

Use an existing native AMD64 Linux machine for deployment assurance. Confirm
that its hardware is x86-64; `uname -m` inside a translated container can also
print `x86_64`. Install OTP 28, rebar3, Git, a C/C++ build toolchain, and your
container runtime. From the framework checkout on that machine, run:

```sh
rebar3 eunit
escript scripts/test_distribution
```

Expect passing framework tests and separate package consumers. Then generate
and build the app on that host using the
[container deployment guide](../site/priv/views/docs/docker.md), exercise its HTTP
pages and compiled assets, run packaged RPC and crypto checks, and confirm
graceful shutdown. Test the finished image with its ordinary VM defaults.
The guide's generated app resolves a published framework tag. For unreleased
production-image evidence, explicitly point its dependencies at a current-source
Git fixture, as the Apple runner does; record the resolved revision. Without that
rewrite, only the framework and standalone package checks above cover the checkout.
The Apple runner itself requires macOS and cannot orchestrate this native host.
Record the hardware, image digests and actual results separately; these steps
describe required verification, not a native AMD64 pass collected here.

## Diagnose a failure

Use `--keep-images` to retain the runner’s built images for inspection:

```sh
escript scripts/test_containers --arch arm64 --keep-images
```

The runner still owns its temporary containers and source fixtures. Inspect the
phase output first: dependency/image pulls, Linux compilation/tests, production
image build, startup/HTTP, and shutdown have different causes. Confirm the
runtime system is running before retrying. Keep credentials out of captured logs.
Run image builds serially with this check: a builder connection closed during
overlapping builds in the initial investigation; the cause was not established.
On normal completion or a
caught failure, the runner removes its temporary containers, source fixtures, and
images by default. A hard interruption may need manual cleanup of the named
resources, and a timed-out build may finish after cleanup. Shared base images
and the builder's cache remain for later runs. Cleanup failures name the resource
that needs inspection. Avoid global prune commands while other work uses the runtime.
When your image builds are finished, `container builder stop` releases the builder
VM's memory while retaining its cache. A later build starts it again.

## Record evidence and measurements

Add the results to the pull request. Record the checkout revision, exact host OS/hardware, runtime version, Linux base
image and resolved digest, OTP/rebar3 versions, target architecture, and whether
execution is native or translated. Record each command, exit status, and retained
log/artifact paths. Distinguish the Linux package checks from the production-image
smoke and the separate macOS integration checks.

Measure a cold build separately from a warm rebuild, noting what was cached.
Record elapsed time, final image size and how it was measured, and idle resource
usage only when actually collected. Include the sampling tool, interval, and
runtime overhead in resource measurements. Do not infer application memory from
whole-VM memory or compare native and translated timing without labeling them.
