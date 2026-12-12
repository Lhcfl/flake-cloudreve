{
  lib,
  stdenv,
  buildGoModule,
  fetchFromGitHub,
  fetchYarnDeps,
  yarnConfigHook,
  yarnBuildHook,
  nodejs,
  jq,
  zip,
  runCommandLocal,
  # Version of Cloudreve to build. Keep in sync with the frontend revision below.
  version ? "4.19.1",
  # Git tag/commit of cloudreve/Cloudreve to build.
  rev ? version,
  # Short commit of cloudreve/Cloudreve, injected into the binary.
  # NOT named `commit`: `callPackage` would silently override it with pkgs.commit.
  lastCommit ? "a8becb9",
  # Submodule revision of cloudreve/frontend pinned by the Cloudreve tag above.
  frontendRev ? "19da0fe1ecd40971fafa813983d769fdce41573c",
}:

let
  cloudreveSrc = fetchFromGitHub {
    owner = "cloudreve";
    repo = "Cloudreve";
    rev = rev;
    hash = "sha256-55itxJOIZvhbVw2hFMokLdt1Xja9hoZMpABOd7Shavs=";
  };

  frontendSrc = fetchFromGitHub {
    owner = "cloudreve";
    repo = "frontend";
    rev = frontendRev;
    hash = "sha256-/NXfefR3cKS5+02iuocJA0ncTISqYOskfkN8VFYgyag=";
  };

  # Upstream's lockfile mixes registry.npmjs.org, registry.yarnpkg.com and a
  # Microsoft Azure DevOps npm mirror (`.../_packaging/.../npm/registry/`), none
  # of which are reliably reachable from the build sandbox. Yarn's registry
  # mirrors npm, so rewrite all of them; the lockfile integrity hashes still
  # verify the content. `scripts/update.sh` prefetches the offline cache from
  # exactly this file, so keep the rewrite here and nowhere else.
  patchedYarnLock = runCommandLocal "cloudreve-frontend-yarn.lock" { } ''
    sed -e 's#https://registry.npmjs.org/#https://registry.yarnpkg.com/#g' \
      -e 's#https://[^"/]*\.pkgs\.visualstudio\.com/[^"/]*/_packaging/[^"/]*/npm/registry/#https://registry.yarnpkg.com/#g' \
      ${frontendSrc}/yarn.lock > $out
  '';

  # Builds the SPA and packs it into the assets.zip that the Go binary embeds.
  assets = stdenv.mkDerivation {
    pname = "cloudreve-assets";
    inherit version;

    src = frontendSrc;

    nativeBuildInputs = [
      jq
      nodejs
      yarnConfigHook
      yarnBuildHook
      zip
    ];

    offlineCache = fetchYarnDeps {
      yarnLock = patchedYarnLock;
      hash = "sha256-6mRSovoYTngrlkyCO2sjqukjQ8v7DhGWJjlxN59l8VU=";
    };

    # The release script runs `yarn version --new-version <version>`, which needs
    # a git repository. Patch package.json directly instead; the version is read
    # by vite from npm_package_version during the build.
    postPatch = ''
      cp -f ${patchedYarnLock} yarn.lock

      jq '.version = "${version}"' package.json > package.json.new
      mv package.json.new package.json
    '';

    NODE_OPTIONS = "--max-old-space-size=8192";

    installPhase = ''
      runHook preInstall

      # Cloudreve reads the embedded archive as `fs.Sub(statics, "assets/build")`,
      # so the zip must have that exact layout.
      mkdir -p assets
      cp -r build assets/build

      # Normalise file metadata and ordering so the archive (and therefore the
      # Go binary that embeds it) is reproducible.
      find assets -exec touch -h -d @1 {} +
      find assets -print | LC_ALL=C sort > files.txt

      mkdir -p $out
      zip -qX -@ "$out/assets.zip" < files.txt

      runHook postInstall
    '';

    meta = {
      description = "Web frontend bundle embedded into Cloudreve";
      homepage = "https://cloudreve.org";
      license = lib.licenses.gpl3Only;
    };
  };
in
buildGoModule {
  pname = "cloudreve";
  inherit version;

  src = cloudreveSrc;

  # Cloudreve uses the pure-Go modernc.org/sqlite driver, so CGO is not needed.
  env.CGO_ENABLED = 0;

  vendorHash = "sha256-iaLsmB96kAb47Vn2ocZUXiaxLwm/PYCUzi8pDcFmlPM=";

  subPackages = [ "." ];

  ldflags = [
    "-s"
    "-w"
    "-X github.com/cloudreve/Cloudreve/v4/application/constants.BackendVersion=${version}"
    "-X github.com/cloudreve/Cloudreve/v4/application/constants.LastCommit=${lastCommit}"
  ];

  preBuild = ''
    install -Dm644 ${assets}/assets.zip application/statics/assets.zip
  '';

  # `scripts/update.sh` prefetches the Yarn offline cache hash from this file.
  passthru = { inherit patchedYarnLock; };

  # `go install` names the binary after the import path ("Cloudreve").
  postInstall = ''
    if [ -e "$out/bin/Cloudreve" ]; then
      mv "$out/bin/Cloudreve" "$out/bin/cloudreve"
    fi
  '';

  meta = {
    description = "Self-hosted file management and sharing system (built from source)";
    longDescription = ''
      Cloudreve is a self-hosted file management and sharing system that
      supports multiple storage backends (local, S3, OneDrive, Google Drive,
      ...) and can be used as a personal cloud drive or a shared file hosting
      platform.

      This package builds Cloudreve from source, including the web frontend.
    '';
    homepage = "https://cloudreve.org";
    downloadPage = "https://github.com/cloudreve/Cloudreve/releases";
    changelog = "https://github.com/cloudreve/Cloudreve/releases/tag/${version}";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.unix;
    mainProgram = "cloudreve";
  };
}
