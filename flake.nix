{
  description = "devenv";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay.url = "github:oxalica/rust-overlay";
    rust-overlay.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, flake-utils, rust-overlay }: flake-utils.lib.eachDefaultSystem (
    system:
    let
      pkgs = import nixpkgs {
        inherit system;
        overlays = [ rust-overlay.overlays.default ];
      };
      rust = pkgs.rust-bin.stable."1.100.0".minimal.override {
        extensions = [ "rustfmt" "clippy" ];
        targets = [
          "aarch64-apple-darwin"
          "x86_64-apple-darwin"
          "aarch64-unknown-linux-gnu"
          "x86_64-unknown-linux-gnu"
          "aarch64-unknown-linux-musl"
          "x86_64-unknown-linux-musl"
        ];
      };
    in
    {
      devShell = pkgs.mkShell {
        buildInputs = with pkgs; [
          zig
          zls
          rust
        ];

        shellHook = pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
          export NIX_CFLAGS_COMPILE="$NIX_CFLAGS_COMPILE -iframework $SDKROOT/System/Library/Frameworks"
          export NIX_LDFLAGS="$NIX_LDFLAGS -L$SDKROOT/usr/lib"
        '';
      };
    }
  );
}
