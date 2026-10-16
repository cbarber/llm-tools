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
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true;
          overlays = [ (import ./overlays) ];
        };
        tools = import ./tools {
          inherit pkgs;
          backlog = backlog-md.packages.${system}.backlog-md;
        };
      in
      {
        packages = {
          claude-code = import ./agents/claude-code { inherit pkgs tools; };
          opencode = import ./agents/opencode { inherit pkgs tools; };
          work-record = tools.work-record;
        };

        devShells = {
          inherit pkgs tools;
          claude-code = self.packages.${system}.claude-code;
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
