{
  lib,
  dprint,
  jq,
  fetchurl,
  runCommand,
  makeWrapper,
  xxhash,

  dprintJson,
}:

let
  dprintConfig = builtins.fromJSON (builtins.readFile dprintJson);

  hashes = {
    "https://plugins.dprint.dev/typescript-0.85.0.wasm" =
      "sha256-FMMoXkWL7oTZYCbh108dJtziUKgvvGH6FwK/cglUGLo=";
    "https://plugins.dprint.dev/typescript-0.88.1.wasm" =
      "sha256-6ihMZIWi9GyNy1ePipVv+LUn0h/khSNuNzPzqhEL7/8=";
    "https://plugins.dprint.dev/typescript-0.88.9.wasm" =
      "sha256-kZoRSCd5SozS8D2P/EYtyTzVfOdbZVDGsbzebu9InHI=";
    "https://plugins.dprint.dev/typescript-0.93.0.wasm" =
      "sha256-wq6A+Dk6bGN9bLGnEFONLnFRSEnhbAu2TOJGFZHtEn8=";
  };

  prefetchPlugin =
    url:
    fetchurl {
      inherit url;
      sha256 =
        hashes."${url}" or (throw "No known hash for dprint plugin '${url}', please update release.nix");
    };

  plugins = map prefetchPlugin dprintConfig.plugins;

  # used to map nix paths back to their remote urls in the plugin cache
  # manifest so that the original dprint.json can be used
  urls = builtins.listToAttrs (
    map (p: {
      name = "local:${builtins.unsafeDiscardStringContext p}";
      value = "remote:${p.url}";
    }) plugins
  );

  dprintCache =
    runCommand "dprint-cache"
      {
        nativeBuildInputs = [
          dprint
          jq
          xxhash
        ];

        mapping = builtins.toJSON urls;

        simplifiedConfig = builtins.toJSON {
          inherit plugins;
        };

        passAsFile = [ "simplifiedConfig" ];
      }
      (
        ''
          mkdir -p "$out"
          export DPRINT_CACHE_DIR="$out"

          # run dprint so it caches the plugins
          dprint output-file-paths -c "$simplifiedConfigPath"

          # cleanup lock files
          rm -r "$out/locks"
        ''

        + (
          if lib.versionAtLeast dprint.version "0.55.0" then
            # Plugins are cached under a hash of the environment and their path,
            # recompute the hash for the original path, and move the plugin there,
            # fixing up the manifest along the way.
            #
            ''
              for manifest in $out/plugins/*.json; do
                local_cache_key=$(basename "$manifest")
                local_cache_key=''${local_cache_key%.json}

                read -r remote_cache_key rest < <(
                  jq -j --argjson mapping "$mapping" \
                    '"\(.signature)\u0000\($mapping[.source])"' \
                    "$manifest" \
                    | xxhsum -
                )

                jq --argjson mapping "$mapping" '
                  del(.localStamps) |
                  .source = $mapping[.source] |
                  .createdTime = 1
                ' \
                  < $out/plugins/$local_cache_key.json \
                  > $out/plugins/$remote_cache_key.json

                rm $out/plugins/$local_cache_key.json

                mv $out/plugins/$local_cache_key.cwasm \
                   $out/plugins/$remote_cache_key.cawsm
              done
            ''
          else
            ''
              # map keys with nix paths back to the original urls
              # also fixes createdTime to epoch
              jq --argjson mapping "$mapping" '
                if .schemaVersion != 8 then error("dprint cache schema version changed") end |
                .plugins |= with_entries(.key = $mapping[.key] | .value.createdTime = 1)
              ' "$out/plugin-cache-manifest.json" > tmp.json
              mv tmp.json "$out/plugin-cache-manifest.json"
            ''
        )
      );
in
runCommand "dprint-wrapped"
  {
    nativeBuildInputs = [ makeWrapper ];
  }
  ''
    mkdir -p "$out/bin"
    makeWrapper "${dprint}/bin/dprint" "$out/bin/dprint" \
      --set DPRINT_CACHE_DIR "${dprintCache}"
  ''
