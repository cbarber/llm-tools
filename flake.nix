{
  description = "LLM agent tools and experimental environments";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    backlog-md.url = "github:MrLesk/Backlog.md";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      backlog-md,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgsFor =
          system:
          import nixpkgs {
            inherit system;
            config.allowUnfree = true;
            overlays = [ (import ./overlays) ];
          };
        toolsFor =
          system:
          import ./tools {
            pkgs = pkgsFor system;
            backlog = backlog-md.packages.${system}.backlog-md;
          };
        pkgs = pkgsFor system;
        tools = toolsFor system;
        guestSystem = builtins.replaceStrings [ "darwin" ] [ "linux" ] system;
        agent-vm = import ./tools/agent-vm.nix {
          inherit pkgs tools;
          guestPkgs = pkgsFor guestSystem;
          guestTools = toolsFor guestSystem;
        };
      in
      {
        packages = {
          claude-code = import ./agents/claude-code { inherit pkgs tools; };
          opencode = import ./agents/opencode { inherit pkgs tools; };
          inherit agent-vm;
          claude-code-vm = import ./agents/claude-code {
            inherit pkgs tools;
            sandbox = "${agent-vm}/bin/agent-vm";
          };
          work-record = tools.work-record;
        };

        devShells = {
          inherit pkgs tools;
          claude-code = self.packages.${system}.claude-code;
          claude-code-vm = self.packages.${system}.claude-code-vm;
          opencode = self.packages.${system}.opencode;
          claude-code-auth = import ./agents/claude-code/auth.nix { inherit pkgs; };
          opencode-auth = import ./agents/opencode/auth.nix { inherit pkgs; };
          default = pkgs.mkShell {
            name = "dev-shell";
            buildInputs =
              with pkgs;
              [
                claude-code
                typescript
                vtsls
                bun
                tools.spr
                shellcheck
                markdownlint-cli2
                nixfmt
                pre-commit
                bats
                opencode
                tools.backlog
                tools.work-record
                tools.fence
              ]
              ++ lib.optionals stdenv.hostPlatform.isLinux [ bubblewrap ];
          };
        };
      }
    );
}
