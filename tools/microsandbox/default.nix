{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:

let
  version = "0.8.7";
  hashes = {
    x86_64-linux = "sha256-entpFPWLwIBlhbEozpmyYIiyVypCvodTHvRCQoG0JXI=";
    aarch64-linux = "sha256-Mt8HP2BkW6S+KLEL6sMLR7bqLRUR1CBk78mknN9+rW0=";
    aarch64-darwin = "sha256-GVa1Q1xQezeVOgMELU75uCqYdKcBZDKok1Us2Sf4o38=";
  };
  inherit (stdenv.hostPlatform) system isLinux;
  platform = "${if isLinux then "linux" else "darwin"}-${stdenv.hostPlatform.parsed.cpu.name}";
in
stdenv.mkDerivation {
  pname = "microsandbox";
  inherit version;

  src = fetchurl {
    url = "https://github.com/superradcompany/microsandbox/releases/download/v${version}/microsandbox-${platform}.tar.gz";
    hash = hashes.${system} or (throw "microsandbox: unsupported system ${system}");
  };
  sourceRoot = ".";

  nativeBuildInputs = lib.optionals isLinux [ autoPatchelfHook ];
  buildInputs = lib.optionals isLinux [ stdenv.cc.cc.lib ];

  # Stripping would invalidate the macOS hypervisor entitlement signature.
  dontStrip = true;

  installPhase = ''
    install -Dm755 msb $out/bin/msb
    install -Dm644 -t $out/lib libkrunfw*
  ''
  + lib.optionalString isLinux ''
    $CC -shared -fPIC -O2 -o $out/lib/libdropnoatime.so ${./drop-noatime.c}
    patchelf --add-needed libdropnoatime.so --add-rpath $out/lib $out/bin/msb
  '';

  meta = {
    description = "MicroVM sandboxes for untrusted workloads";
    homepage = "https://github.com/superradcompany/microsandbox";
    license = lib.licenses.asl20;
    mainProgram = "msb";
    platforms = lib.attrNames hashes;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
