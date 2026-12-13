# Builds the same CLI (tests/app) with both builders and checks that each turns example.md into expected.json.
# Also runs a script (tests/native) whose dependencies need install scripts with both builders.
{
  pkgs,
  buildPnpmPackage,
  buildPnpmGranularPackage,
}:
let
  inherit (pkgs)
    lib
    runCommand
    writeClosure
    nodejs
    esbuild
    jq
    python3
    node-gyp
    ;

  src = ./app;

  # Bundles the app and its dependencies into a single file with vite
  bundled = buildPnpmPackage {
    name = "md2json-bundled";
    inherit src;
    buildPhase = ''
      runHook preBuild
      pnpm exec tsc
      pnpm exec vite build
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm644 dist/md2json.js $out/md2json.js
      runHook postInstall
    '';
  };

  # Only transpiles each file to JS with esbuild; dependencies are resolved through the package map
  granular = buildPnpmGranularPackage {
    name = "md2json-granular";
    inherit src;
    production = true;
    nativeBuildInputs = [ esbuild ];
    buildPhase = ''
      runHook preBuild
      for pkg in packages/*; do
        esbuild "$pkg"/src/*.ts --outdir="$pkg/dist" --format=esm --platform=node
      done
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp package.json $out
      for pkg in packages/*; do
        mkdir -p "$out/$pkg"
        cp -r "$pkg/package.json" "$pkg/dist" "$out/$pkg"
      done
      runHook postInstall
    '';
  };

  # pnpm runs the install scripts during pnpm install; the script runs while node_modules exists
  nativeBundled = buildPnpmPackage {
    name = "native-bundled";
    src = ./native;
    nativeBuildInputs = [
      python3
      node-gyp
    ];
    npm_config_nodedir = nodejs;
    buildPhase = ''
      runHook preBuild
      node main.cjs > output.json
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm644 output.json $out/output.json
      runHook postInstall
    '';
  };

  # Each package in allowBuilds gets its own derivation that runs its install scripts
  nativeGranular = buildPnpmGranularPackage {
    name = "native-granular";
    src = ./native;
    dontBuild = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp package.json main.cjs $out
      runHook postInstall
    '';
  };

  expectOutput =
    name: command:
    runCommand "test-${name}" { nativeBuildInputs = [ nodejs ]; } ''
      ${command} --pretty < ${./app/example.md} > output.json
      diff -u ${./expected.json} output.json
      touch $out
    '';

  expectNativeOutput =
    name: command:
    runCommand "test-${name}" { nativeBuildInputs = [ nodejs ]; } ''
      ${command} > output.json
      diff -u ${./native-expected.json} output.json
      touch $out
    '';

  # tests/git-app uses a type: git lockfile entry mirroring pnpm's output for private GitHub repositories
  gitBundled = buildPnpmPackage {
    name = "git-bundled";
    src = ./git-app;
    buildPhase = ''
      runHook preBuild
      node main.mjs > output.txt
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm644 output.txt $out/output.txt
      runHook postInstall
    '';
  };

  gitGranular = buildPnpmGranularPackage {
    name = "git-granular";
    src = ./git-app;
    production = true;
    dontBuild = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp package.json main.mjs $out
      runHook postInstall
    '';
  };
in
{
  build-package = expectOutput "build-package" "node ${bundled}/md2json.js";

  # Neither node_modules nor tarballs end up in the output closure
  build-package-closure = runCommand "test-build-package-closure" { } ''
    if grep -E 'node_modules|\.tgz$' ${writeClosure [ bundled ]}; then
      echo "closure of ${bundled} contains build-time dependencies" >&2
      exit 1
    fi
    touch $out
  '';

  build-granular-package-loader = expectOutput "build-granular-package-loader" "env ${lib.escapeShellArgs granular.nodeEnv.loader} node ${granular}/packages/cli/dist/cli.js";

  build-granular-package-experimental = expectOutput "build-granular-package-experimental" "env ${lib.escapeShellArgs granular.nodeEnv.experimental} node ${granular}/packages/cli/dist/cli.js";

  # With production = true, devDependencies are left out of the package map
  build-granular-package-production =
    runCommand "test-build-granular-package-production"
      {
        nativeBuildInputs = [ jq ];
      }
      ''
        jq -e '.packages | keys | map(select(startswith("vite@") or startswith("typescript@"))) == []' \
          ${granular}/.package-map.json
        touch $out
      '';

  build-package-native = expectNativeOutput "build-package-native" "cat ${nativeBundled}/output.json";

  build-granular-package-native = expectNativeOutput "build-granular-package-native" "env ${lib.escapeShellArgs nativeGranular.nodeEnv.loader} node ${nativeGranular}/main.cjs";

  build-package-git = runCommand "test-build-package-git" { } ''
    test "$(cat ${gitBundled}/output.txt)" = "ok"
    touch $out
  '';

  build-granular-package-git =
    runCommand "test-build-granular-package-git"
      {
        nativeBuildInputs = [ nodejs ];
      }
      ''
        env ${lib.escapeShellArgs gitGranular.nodeEnv.loader} node ${gitGranular}/main.mjs
        touch $out
      '';

  git-unsupported-repo =
    let
      pnpmLib = pkgs.callPackage ../lib.nix { };
      inherit (pnpmLib) parseGitHubRepo fetchLockfilePackage;
      validGitHub = parseGitHubRepo "https://github.com/herp-inc/tsconfig.json.git";
      unsupportedParse = builtins.tryEval (parseGitHubRepo "https://gitlab.com/example/repo.git");
      unsupportedFetch = builtins.tryEval (
        (fetchLockfilePackage { default = "https://registry.npmjs.org"; }
          "example@git+https://gitlab.com/example/repo.git#0123456789abcdef0123456789abcdef01234567"
          {
            resolution = {
              type = "git";
              repo = "https://gitlab.com/example/repo.git";
              commit = "0123456789abcdef0123456789abcdef01234567";
            };
          }
        ).drvPath
      );
    in
    assert
      validGitHub == {
        owner = "herp-inc";
        repo = "tsconfig.json";
      };
    assert !unsupportedParse.success;
    assert !unsupportedFetch.success;
    runCommand "test-git-unsupported-repo" { nativeBuildInputs = [ nodejs ]; } ''
      mkdir -p "$TMPDIR/project/node_modules/.pnpm/pkg"
      cat > "$TMPDIR/project/node_modules/.package-map.json" <<'EOF'
      {
        "packages": {
          "example@git+https://gitlab.com/example/repo.git#0123456789abcdef0123456789abcdef01234567": {
            "url": "./.pnpm/pkg",
            "dependencies": {}
          }
        }
      }
      EOF
      cat > "$TMPDIR/lock.json" <<'EOF'
      {
        "packages": {
          "example@git+https://gitlab.com/example/repo.git#0123456789abcdef0123456789abcdef01234567": {
            "resolution": {
              "type": "git",
              "repo": "https://gitlab.com/example/repo.git",
              "commit": "0123456789abcdef0123456789abcdef01234567"
            }
          }
        },
        "snapshots": {
          "example@git+https://gitlab.com/example/repo.git#0123456789abcdef0123456789abcdef01234567": {}
        }
      }
      EOF
      echo '{}' > "$TMPDIR/workspace.json"
      if node ${../package-map/resolve.mjs} "$TMPDIR/project" "$TMPDIR/lock.json" "$TMPDIR/workspace.json" >"$TMPDIR/out.log" 2>"$TMPDIR/err.log"; then
        echo "expected resolve.mjs to fail for non-github.com git repository" >&2
        exit 1
      fi
      grep -F "git: dependencies are supported only for github.com repositories" "$TMPDIR/err.log"
      touch $out
    '';
}
