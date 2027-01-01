# The agent VM launcher. guestPkgs and guestTools are always Linux packages.
{
  pkgs,
  tools,
  guestPkgs,
  guestTools,
}:

let
  guestEnv = guestPkgs.buildEnv {
    name = "agent-vm-guest";
    pathsToLink = [
      "/bin"
      "/share/zoneinfo"
    ];
    ignoreCollisions = true;
    paths = [
      guestPkgs.bashInteractive
      guestPkgs.claude-code
      guestPkgs.coreutils
      guestPkgs.diffutils
      guestPkgs.findutils
      guestPkgs.gawk
      guestPkgs.gh
      guestPkgs.git
      guestPkgs.gnugrep
      guestPkgs.gnused
      guestPkgs.nix
      guestPkgs.ripgrep
      guestPkgs.tzdata.out
    ]
    ++ pkgs.lib.subtractLists [
      guestTools.fence
      guestTools.iron-proxy
    ] guestTools.all;
  };
in
pkgs.writeShellApplication {
  name = "agent-vm";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.flock
    pkgs.git
    pkgs.jq
    pkgs.sqlite
  ]
  ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.bubblewrap ];
  text = ''
    export MSB_BIN=${tools.microsandbox}/bin/msb
    export MSB_PATH=$MSB_BIN
    export MSB_LIBKRUNFW_PATH
    MSB_LIBKRUNFW_PATH=$(echo ${tools.microsandbox}/lib/libkrunfw*)
    export IRON_PROXY_PATH=${tools.iron-proxy}/bin/iron-proxy
    export GUEST_ENV=${guestEnv}
    export TOOLS_DIR=${./.}
    exec ${./agent-vm.sh} "$@"
  '';
}
