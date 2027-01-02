# Agent Sandboxing

Agents run in a deny-by-default sandbox via [fence](https://github.com/fencesandbox/fence), which wraps bubblewrap on Linux and Seatbelt on macOS behind one JSON config. The security model is the same on both platforms.

## Security Model

| Category | Access |
| --- | --- |
| Project directory | read-write |
| Temp workspace (`$AGENT_WORK_DIR`) | read-write |
| Agent config/cache dirs (`~/.config/opencode`, etc.) | read-write |
| Git identity files (`~/.gitconfig`, `~/.ssh/known_hosts`) | read-only |
| direnv allows (`~/.local/share/direnv`) | read-only |
| OS directories (`/usr`, `/bin`, `/lib`, `/nix`, etc.) | read-only |
| Nix daemon socket | untrusted client |
| `~/.ssh` (keys), `~/.gnupg` | **denied** |
| Host IPC sockets that act outside the sandbox | **masked** (see below) |
| Rest of home directory | **denied** |
| Other project directories | **denied** |

## Configuration

`agent-sandbox.sh` builds a per-session fence config with `defaultDenyRead: true` — only paths in `allowRead`/`allowWrite` are visible; everything else is absent. Path lists are built by `setup-sandbox-paths.sh` from the project directory, git dirs, agent config/cache dirs, and `$PATH`.

Key environment variables:

- `SANDBOX_EXTRA_RO=path1:path2` — additional read-only paths
- `SANDBOX_EXTRA_RW=path1:path2` — additional read-write paths. On Linux, paths under `/dev/` (except `/dev/shm`) go to fence's `devices.allow`, because `allowWrite` mounts are `nodev` and a device node on one cannot be opened. For an NVIDIA GPU: `/dev/nvidiactl:/dev/nvidia0:/dev/nvidia-uvm:/dev/nvidia-uvm-tools:/dev/nvidia-modeset:/dev/dri`. This exposes the GPU driver's ioctl interface to the agent
- `SANDBOX_LOCAL_OUTBOUND_PORTS=5432:6379` — host loopback ports available inside Fence on Linux
- `FENCE_PATH` — path to the `fence` binary (set by the nix shellHook)

## Launching PATH

Shells outside the sandbox run bare names through the PATH the agent was launched with, which can list directories the sandbox can write, such as `.direnv/bin` in the project or `~/.cargo/bin`. `agent-sandbox.sh` adds to `denyWrite` every PATH directory that resolves strictly inside a writable mount, and every directory between that mount and it; fence re-mounts `denyWrite` paths read-only after the writable mounts. Pinning the ancestors keeps the agent from renaming one aside and creating a fresh directory at the PATH location. A PATH directory that does not exist yet is created first, because fence skips missing paths. Inside the sandbox, `cargo install` and similar tools can no longer place binaries in those directories.

The launch is refused when a PATH entry cannot be pinned:

- a relative or empty entry (`.`, `bin`, or `::`), which follows the shell's working directory, usually the writable project;
- an entry with `..` after a directory inside a writable mount that does not exist, because fence skips a missing path and the agent could create a symlink there that `..` then follows;
- an entry that is itself a writable mount, such as the project root, because pinning it would make the whole mount read-only;
- an entry that passes through a symlink held directly by a writable mount (a `result` link in the project), because a mount cannot cover a symlink and the agent could re-point it;
- any PATH directory holding a symlink whose resolution passes through a path the sandbox can write (`.direnv/bin/foo -> ../../tools/foo`, `~/.local/bin/foo -> ~/src/project/foo`, or a link through a `result` symlink in the project), because a read-only mount, or none for a directory outside the writable mounts, covers the link but not its target;
- a pinned PATH directory holding a non-directory with more than one hard link, because its other name may sit in a writable tree. This would also refuse rustup-style proxies, which hard-link one binary under each tool name.

Symlinks resolving outside the writable mounts, such as into `/nix/store`, or to an entry of a pinned directory, are accepted. `/nix/store` is immutable, so PATH directories in it are not scanned and a path is not resolved further once it reaches a store object; a store symlink leading back into a writable mount is trusted. With today's PATH (about a hundred store directories, `.direnv/bin`, `~/.cargo/bin`) the checks add no measurable launch time; a directory outside the store with 1,689 symlinks through `/run/current-system` adds about 1.2 seconds.

Hard links are refused only in pinned directories. A file in a directory outside the writable mounts is writable from the sandbox only if another of its names lies in one, which cannot be found without searching those mounts, and refusing every multiply linked file there would refuse ordinary system binaries. Such a hard link is not detected.

The pins and entries are checked at launch from that PATH. A shell that later adds another sandbox-writable directory to its PATH is not covered.

## Unix Sockets

On Linux fence has no Unix socket policy (`allowUnixSockets` is macOS-only) and binds `/run` read-only, so any socket the user can connect to on the host is reachable unless its path is hidden. `agent-sandbox.sh` adds each socket that acts outside the sandbox to `denyRead`; fence then binds `/dev/null` over a socket (a connect fails with `ECONNREFUSED` because the path is no longer a socket) or an empty tmpfs over a directory. Paths that do not exist at launch are skipped. `$RUNTIME` below is `$XDG_RUNTIME_DIR`, else `/run/user/$(id -u)`.

A socket is masked when it runs commands, acts with the user's or root's authority, or reaches input, audio or screen devices. It is kept when its service checks the caller's credentials itself or only answers queries and accepts logs.

Audit of the sockets reachable from inside the sandbox on a NixOS/Hyprland host (TASK-104, connect-only probes):

| Socket | Decision | Reason |
| --- | --- | --- |
| `$RUNTIME/bus`, and the path in `DBUS_SESSION_BUS_ADDRESS` | masked | Session bus: `systemd-run --user` (`StartTransientUnit`) and other services run commands as the user |
| `$RUNTIME/systemd/private`, `$RUNTIME/systemd/io.systemd.Manager` | masked | User systemd manager: starts units outside the sandbox |
| `$RUNTIME/systemd/notify`, `$RUNTIME/systemd/report/io.systemd.Manager` | kept | Notifications from non-unit processes are ignored; report is read-only metrics |
| `$RUNTIME/podman/podman.sock`, `$RUNTIME/docker.sock` | masked | Rootless container API: a container can mount the user's home |
| `/run/podman/podman.sock`, `/run/docker.sock` | masked | Rootful container API: root on the host (podman's was connectable through a supplementary group) |
| `SSH_AUTH_SOCK`, `$RUNTIME/gcr/ssh`, `$RUNTIME/gcr/.ssh` | masked | SSH agent signs as the user; the sandbox has no SSH keys by design |
| `$RUNTIME/gnupg` (gpg-agent `S.gpg-agent*`) | masked | Signs and decrypts as the user; `~/.gnupg` is already denied |
| `$RUNTIME/keyring` (`control`, `pkcs11`) | masked | GNOME Keyring holds the user's secrets and keys |
| `$RUNTIME/hypr`, `SWAYSOCK`, `NIRI_SOCKET` | masked | Compositor IPC runs commands (`hyprctl dispatch exec`, `swaymsg exec`, `niri msg action spawn`) |
| `$RUNTIME/$WAYLAND_DISPLAY` | masked | Wayland clients can use virtual keyboard and screencopy protocols on wlroots-style compositors |
| `/tmp/.X11-unix` (`X0`) | masked | X11 clients can inject keystrokes (XTEST) and read other windows |
| `${TMUX_TMPDIR:-/tmp}/tmux-$UID` | masked | `tmux send-keys` types into panes outside the sandbox |
| `$RUNTIME/pipewire-0`, `$RUNTIME/pipewire-0-manager`, `$RUNTIME/pulse/native` | masked | Microphone capture and audio graph control |
| `$RUNTIME/voxtype/audio.sock` | masked | Voice typing daemon types text into the focused window |
| `$RUNTIME/wayland-1-awww-daemon.sock` | kept | Wallpaper daemon; sets the wallpaper only |
| `$RUNTIME/discord-ipc-*` | kept | Discord RPC; anything beyond presence needs the user's approval in Discord |
| `$RUNTIME/speech-dispatcher/speechd.sock` | kept | Speech output only |
| `/run/dbus/system_bus_socket` | masked | Sandbox processes are in the user's active session, so polkit `allow_active` actions (power off, mounts, network changes) are granted |
| `/run/tailscale/tailscaled.sock` | masked | Tailscale local API: status of the tailnet, and as an operator user, `serve`/`funnel` of local ports |
| `/run/clamav/clamd.ctl` | masked | Accepts `SHUTDOWN` from any local user |
| `/nix/var/nix/daemon-socket/socket` | kept | Nix daemon; the user is an untrusted client (TASK-91) |
| `/run/nscd/socket`, `/run/systemd/userdb/*`, `/run/systemd/resolve/*` | kept | Name, user and DNS lookups the sandbox needs |
| `/run/systemd/journal/*` | kept | Logging only |
| `/run/systemd/io.systemd.{Credentials,Hostname,Login,ManagedOOM,Manager}`, `/run/systemd/oom/*`, `/run/systemd/report/*`, `/run/systemd/notify` | kept | System varlink: privileged methods check the caller's credentials; the rest are read-only |
| `/run/systemd/private`, `/run/udev/*`, `/run/systemd/coredump`, `/run/systemd/io.systemd.{BootControl,JournalAccess}`, `/run/greetd-*.sock` | kept | Root-only: connect fails with `EACCES` |
| `/run/polkit/agent-helper.socket` | kept | Authentication needs a cookie issued to a registered agent |
| `/run/ssh-unix-local/socket` | kept | Local sshd; needs keys, which the sandbox does not have |
| `/run/cups/cups.sock` | kept | Printing; administration requires authentication |
| `/run/acpid.socket` | kept | ACPI event stream, read-only |
| This session's `fence-{http,socks}-*.sock` | kept | fence's own proxy bridges, which carry the sandbox's network traffic |
| Other sessions' `/tmp/nix-shell.*/fence-{http,socks}-*.sock` | kept (gap) | Reachable through the shared host `/tmp`; they route traffic under that session's egress policy and upstream proxy, bypassing this session's. Masking by path cannot keep up with sessions started later |
| `/tmp/scoped_dir*/SingletonSocket` (Chromium) | kept (gap) | Reachable through the shared host `/tmp`; asks the running browser to open URLs. Its directory name is random |
| `~/.config/herdr/herdr.sock` and other sockets under `$HOME` | denied | Home is not readable (`defaultDenyRead`), though `HERDR_SOCKET_PATH` still names it |

Gaps:

- **Unlisted and later sockets.** Masks are per path and resolved at launch. A socket created after launch, or one not in the list (for example Neovim's `$RUNTIME/nvim.*.0` server, kitty or WezTerm remote control, Zellij, Emacs server), stays reachable. Several of these run commands.
- **Recreated sockets.** A masked socket file is covered by a `/dev/null` bind in the sandbox's mount namespace. When the host unlinks that path (a service restart, socket reactivation, a new `ssh-agent`), Linux since 3.18 detaches mounts on it in every namespace, so the socket recreated at the same path is likely reachable from a running sandbox. This affects the single-file masks (`$RUNTIME/bus`, `$RUNTIME/systemd/private`, `$RUNTIME/systemd/io.systemd.Manager`, `$RUNTIME/gcr/ssh`, `SSH_AUTH_SOCK`); masked directories stay masked while the directory exists. Not yet verified.
- **Shared `/tmp` and `/run`.** `agent-sandbox.sh` binds the host `/tmp` read-write, and fence binds all of `/run` unless `strictDenyRead` is set. Both expose sockets of other sessions and programs. The structural fixes, `strictDenyRead` with an explicit allowlist of the `/run` paths the sandbox needs, and a private `/tmp` with a per-session work directory, change what every session can see and need a launch outside the sandbox to verify. They are open decisions.
- **Environment.** `DBUS_SESSION_BUS_ADDRESS`, `SSH_AUTH_SOCK`, `DISPLAY`, `WAYLAND_DISPLAY` and `HERDR_SOCKET_PATH` still reach the sandbox. They name masked or denied paths, so clients fail to connect rather than reach the host.
- **Abstract sockets.** Abstract Unix sockets (`@name` in `/proc/net/unix`) have no path to mask and belong to a network namespace. When a credential proxy is configured, fence runs with `--unshare-net` (where the host allows it) and the host's abstract sockets are unreachable. With `allowedDomains: ["*"]` and no proxy, fence skips `--unshare-net`, so every host abstract socket (for example X11's `@/tmp/.X11-unix/X0`) is reachable.
- **macOS.** Seatbelt denies Unix socket connects unless `allowUnixSockets` lists them, and the config lists none. That holds only in proxy mode: with `allowedDomains: ["*"]` fence emits `(allow network*)`, which allows every Unix socket, including `SSH_AUTH_SOCK`. The Linux paths above do not exist on macOS.

`tools/test-agent-sandbox.bats` checks that the deny list carries these paths, and that a masked socket inside the sandbox is `/dev/null` and refuses connects while an unmasked sibling connects. The launch tests need a run outside the sandbox.

## Agent VM

Fence blocks the mounts and namespaces containers need. `agent-vm.sh` instead runs Claude Code in a Linux microVM ([microsandbox](https://github.com/superradcompany/microsandbox)) with its own Docker daemon, so tools such as Testcontainers work:

```bash
nix develop .#claude-code-vm
```

- **Environment.** The VM uses the host's `/nix/store` and time zone. On Linux it also keeps the launching shell's `/nix/store` PATH entries. On macOS the tools are the flake's Linux builds, so packages missing from a binary cache need a Linux builder.
- **Nix.** `nix develop` and `nix build` work in the VM. Paths already in the host's store are reused; new ones go to a layer that is deleted with the VM, and the host's store is never changed. Only `cache.nixos.org` is used as a binary cache. `AGENT_VM_NIX_DISK` sets the layer's size.
- **Files.** The project, its git directories, `~/.claude`, `~/.claude.json` and work records are writable at their host paths; `~/.agents` is read-only. `SANDBOX_EXTRA_RO` and `SANDBOX_EXTRA_RW` add paths. Language caches such as `~/.cargo` are not shared.
- **Secrets.** The VM receives placeholders, and iron-proxy replaces them only in the `Authorization` and `X-Api-Key` headers of requests to each secret's hosts. GitHub, Gitea and Anthropic hosts are built in; any other variable needs an entry in `_secretHosts` (see `AGENT_API_AUTH.md`), and the launch is refused without one. The launch also fails if iron-proxy does not start.
- **Claude login.** The VM gets a placeholder for the current access token, and the refresh token stays on the host. When the token expires, run `claude` on the host to renew it, then relaunch.
- **Protected files.** The agent is root in the VM, so read-only mounts there do not bind it. The git config, git hooks, the files linking a worktree to its repository and writable PATH directories are made read-only on the host around the microsandbox process, with `bwrap` on Linux and `sandbox-exec` on macOS.
- **Docker.** Images and volumes persist per project. A second session in the same project gets a temporary disk. `AGENT_VM_MEMORY`, `AGENT_VM_CPUS` and `AGENT_VM_DOCKER_DISK` set sizes.

Gaps:

- **DNS** is resolved by microsandbox, not iron-proxy, so lookups can carry data out.
- **Containers** do not trust the iron-proxy CA, so HTTPS from inside one fails unless it is given `/run/agent-vm/ca.crt`.
- **Disk limits.** microsandbox lets a session add 4 GiB to each shared directory. `~/.cache` and `~/go` are on the VM's own 20 GiB disk, which is deleted with it.
- **PATH symlinks** are not checked as they are for fence: a link in a PATH directory can lead to a file the VM can write.
- **macOS** is untested.

`tools/test-agent-vm.bats` boots real VMs and must run outside the sandbox.

## Disabling the Sandbox

```bash
AGENT_SANDBOX=false nix develop .#claude-code
```
