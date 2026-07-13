{ lib
, dprint
, jq
, fetchurl
, runCommand
, writeShellScriptBin

, dprintJson
}:

let
  dprintConfig = builtins.fromJSON (builtins.readFile dprintJson);

  hashes = {
    "https://plugins.dprint.dev/typescript-0.85.0.wasm" = "sha256-FMMoXkWL7oTZYCbh108dJtziUKgvvGH6FwK/cglUGLo=";
    "https://plugins.dprint.dev/typescript-0.88.1.wasm" = "sha256-6ihMZIWi9GyNy1ePipVv+LUn0h/khSNuNzPzqhEL7/8=";
    "https://plugins.dprint.dev/typescript-0.88.9.wasm" = "sha256-kZoRSCd5SozS8D2P/EYtyTzVfOdbZVDGsbzebu9InHI=";
    "https://plugins.dprint.dev/typescript-0.93.0.wasm" = "sha256-wq6A+Dk6bGN9bLGnEFONLnFRSEnhbAu2TOJGFZHtEn8=";
  };

  prefetchPlugin = url: fetchurl {
    inherit url;
    sha256 = hashes."${url}" or (throw "No known hash for dprint plugin '${url}', please update release.nix");
  };

  plugins = map prefetchPlugin dprintConfig.plugins;

  normalizeCache = if lib.versionAtLeast dprint.version "0.55.0" then ''
    for metadata in "$out"/plugins/*.json; do
      jq '.createdTime = 1' "$metadata" > "$metadata.tmp"
      mv "$metadata.tmp" "$metadata"
    done
  '' else ''
    jq '
      if .schemaVersion != 8 then error("dprint cache schema version changed") end |
      .plugins |= with_entries(.value.createdTime = 1)
    ' "$out/plugin-cache-manifest.json" > manifest.json
    mv manifest.json "$out/plugin-cache-manifest.json"
  '';

  dprintCache = runCommand "dprint-cache" {
    nativeBuildInputs = [ dprint jq ];

    simplifiedConfig = builtins.toJSON {
      inherit plugins;
    };

    passAsFile = [ "simplifiedConfig" ];
  } ''
    mkdir -p "$out"
    export DPRINT_CACHE_DIR="$out"

    # run dprint so it caches the plugins
    dprint output-file-paths -c "$simplifiedConfigPath"

    # cleanup lock files
    rm -r "$out/locks"

    # dprint does not read createdTime; normalize it so the cache is reproducible.
    ${normalizeCache}
  '';

  pluginFlags = builtins.concatStringsSep " " (map toString plugins);
in
writeShellScriptBin "dprint" ''
  export DPRINT_CACHE_DIR="${dprintCache}"

  case "''${1-}" in
    ""|--help|-h|--version|-V)
      exec "${dprint}/bin/dprint" "$@"
      ;;
    *)
      exec "${dprint}/bin/dprint" "$@" --plugins ${pluginFlags}
      ;;
  esac
''
