# immich-bundle

Offline bundles for [immich](https://immich.app), plus multi-instance deployment.
A bundle is one file with everything a server **without internet access** needs
to run immich: container images, machine-learning models and an installer.

## Quick start

There are no ready-made bundles to download here
([why?](#why-there-are-no-bundles-to-download)). You build your own, in one of
two ways:

| | A: on GitHub | B: on your own machine |
|---|---|---|
| You need | a GitHub account | Linux with Docker (Debian recommended) |
| New immich versions | built automatically every night | run `build.sh` again, or use cron |

### 1. Build the bundle

**A: on GitHub**

1. [**Create your private copy**](https://github.com/new?template_owner=mrwiora&template_name=immich-bundle&visibility=private)
   of this repository. Enter a name, e.g. `immich-bundle`, and check that
   **Private** is selected. Don't use *Fork*: forks of a public repository are
   always public, and then the bundle is not attached.
2. In your copy, open *Actions → Build bundle → Run workflow* and click the
   green button. Leave the version empty for the latest immich release.
3. Wait until the run is green (about 15 minutes).
4. Open *Releases* in your copy and download all `.part-*` files and the
   `.sha256` file. Then put the parts together (replace `v4.0.1` with your
   version):
   ```sh
   cat immich-bundle-v4.0.1.tar.part-* > immich-bundle-v4.0.1.tar
   sha256sum -c immich-bundle-v4.0.1.tar.sha256
   ```

**B: on your own machine**

```sh
git clone https://github.com/mrwiora/immich-bundle && cd immich-bundle
./build.sh            # -> dist/immich-bundle-vX.Y.Z.tar
```

### 2. Install it on the offline server

Copy the `.tar` file to the server, which needs Docker with the compose plugin.
Then run:

```sh
tar -xf immich-bundle-v4.0.1.tar
cd immich-bundle-v4.0.1
./deploy.sh --name immich --dir /srv/immich --port 2283 --start
```

Open `http://<server>:2283` and create the admin account.

### 3. Upgrade later

Back up the database and read the immich release notes. Then repeat step 2 with
the newer bundle and the same `--name` and `--dir`. Your settings and data are
kept. Details: [Deploy](#deploy-offline-host).

If you chose A, your copy also tells you when this repository changes, see
[Updates](#updates).

## Why there are no bundles to download

> [!IMPORTANT]
>
> A bundle contains the machine-learning models that immich normally
> downloads by itself on first use. Not all of them may be passed on freely.
> The face recognition model (`buffalo_l` by
> [InsightFace](https://github.com/deepinsight/insightface#license)) is
> licensed for *non-commercial research purposes only*, so sharing it inside a
> download bundle is not allowed without InsightFace's permission. The other
> parts (immich and VectorChord under AGPL-3.0, CLIP under MIT, the PaddleOCR
> models under Apache-2.0) would also require licence texts and source
> references to be distributed alongside. For that reason, this repository
> only ships the **tooling**, not the result.
>
> Building a bundle for your own use is different: you download the same files
> immich would download on your server anyway. You just do it once, in advance.
>
> Keep the bundles to yourself or your own organisation, and don't upload them
> anywhere public. This note is not legal advice. If you want to pass bundles
> on, check the licences of everything they contain first.

## How it works

`build.sh` automates the manual steps for the latest release:

1. Resolves the latest release tag, e.g. `v3.0.1`. It then downloads that
   release's `docker-compose.yml` and `example.env`, plus `hwaccel.*.yml` if
   the release has them.
2. Starts a throw-away instance. It gets its own project name
   (`immich-bundle-build`) and listens on `127.0.0.1:12283`, so it doesn't collide
   with the instances already running on the server.
3. Uses the API to create the first admin user and upload a sample picture.
   It then runs one smart search, because the text half of the CLIP model only
   loads during a search.
4. Polls the job queues until they are idle, meaning thumbnails, CLIP, face
   detection and recognition, and OCR have all finished and the ML models are
   downloaded. Then, for every further OCR model in `OCR_MODELS`, it switches
   the OCR model and re-runs OCR on all assets, so that model is downloaded
   too. By default both `PP-OCRv5_mobile` (immich's default) and
   `ESLAV__PP-OCRv5_mobile` (Russian, Belarusian, Ukrainian and English) are
   bundled, so either can be selected offline under Administration → Settings
   → Machine Learning → OCR.
5. Exports the model cache from the ML container with
   `docker cp <ml-container>:/cache`. The build instance runs the same patched
   compose file as your instances, so the cache is in `MODEL_LOCATION`.
6. Exports every image the compose file uses into one `docker save` archive.
7. Writes the bundle, deletes the build instance, and optionally uploads the
   result.

## Build

`build.sh`, `deploy.sh` and `upload.sh` are plain shell scripts. They need neither
GitHub Actions nor the `gh` CLI nor a GitHub account.

Requirements: `docker` with the compose plugin, `curl`, `jq`, `tar`, `gzip`,
`sha256sum`, `patch`.

```sh
./build.sh                          # latest release
./build.sh --version v3.0.1         # specific release
./build.sh --sample ~/me.jpg        # real photo with a face (recommended)
./build.sh --keep                   # leave the build instance running to inspect it
./build.sh --upload                 # upload afterwards (see below)
```

Output:

```
dist/immich-bundle-v3.0.1.tar           # the bundle
dist/immich-bundle-v3.0.1.tar.sha256
dist/immich-bundle-latest.tar           # symlink to the newest bundle
work/v3.0.1/cache/                      # extracted model cache (plain folder)
```

### Build from a repository and branch

To test something that is not released yet, e.g. a branch of your own fork,
build the bundle from source:

```sh
./build.sh --source-repo mrwiora/immich --source-ref feat/face-grouping
```

On GitHub, enter the same under *Actions → Build bundle → Run workflow* as
`repository` and `branch`, and leave the version empty.

- `--source-ref` can be a branch, a tag or a full commit SHA. Without
  `--source-repo` it is looked up in `immich-app/immich`. The repository must
  be public.
- The server (including the web UI) and machine-learning images are built from
  that source, the latter for CPU only. The compose file and the database and
  valkey images are the ones that source uses.
- The bundle is named after the ref and the commit, e.g.
  `immich-bundle-source-feat-face-grouping-3f0883b7199b.tar`, and is installed
  with `deploy.sh` like any other. `manifest.json` records the source.
- It also needs `git` and `docker buildx`, takes considerably longer than a
  release bundle and needs about 15 GB more disk space.
- The build runs the code of that branch, so only use repositories you trust.

> [!WARNING]
> Deploy such a bundle as a separate test instance, with its own `--name`,
> `--dir` and `--port`. A branch can change the database in ways that no
> release knows, and then there is no way back to a release without a backup.

### Follow new releases

If the bundle for the current latest release already exists, `build.sh` does
nothing unless you pass `--force`. You can therefore run it from cron to always
follow the latest release:

```cron
0 4 * * *  cd /opt/immich-bundle && ./build.sh --upload >> build.log 2>&1
```

### Bundle content

| file | purpose |
|---|---|
| `images.tar.gz` | `docker save` of all images (server, ML, valkey, postgres, and from immich v4 on also postgres `-upgrade`) |
| `models.tar.gz` | ML model cache (clip, facial-recognition, ocr, …) |
| `docker-compose.yml` | upstream file with `patches/docker-compose.patch` applied (see below) |
| `example.env` | upstream env with `IMMICH_VERSION` pinned, plus `patches/env.additions` |
| `patches/` | the patches used for this bundle |
| `docker-compose.upstream.yml`, `example.upstream.env` | unmodified upstream files |
| `hwaccel.*.yml` | upstream hardware acceleration files (if present) |
| `deploy.sh`, `lib/` | installer for the offline host |
| `postgres.env` | the database image, its PostgreSQL major and the `-upgrade` image (read by `deploy.sh`) |
| `manifest.json`, `images.txt` | version, build info, image references and IDs |
| `SHA256SUMS` | checksums of all of the above |

## Deploy (offline host)

```sh
tar -xf immich-bundle-v3.0.1.tar
cd immich-bundle-v3.0.1
./deploy.sh --name up   --dir /srv/immich/up   --port 2284 --start
./deploy.sh --name down --dir /srv/immich/down --port 2285 --start --skip-load
```

`deploy.sh` does the following:

- verifies the checksums
- runs `docker load` on the images
- copies the patched `docker-compose.yml`
- creates `.env` with `INSTANCE_NAME=<NAME>`, your port and a random `DB_PASSWORD`
- extracts the models to `MODEL_LOCATION` (default `<dir>/model-cache`)

Nothing is pulled from the internet: start the instance with
`docker compose up -d --pull never`.

**Upgrades:** run `deploy.sh` with the same `--name` and `--dir` from a newer
bundle. It keeps your `.env` and only updates `IMMICH_VERSION`, the compose
file and the models. It saves `.bak` copies of the previous `.env` and
compose file. Back up the database and read the immich release notes before
upgrading.

**PostgreSQL major upgrades:** immich v4 moved from PostgreSQL 14 to 19. The
release's compose file names the plain PostgreSQL 19 image, which refuses to
start on a PostgreSQL 14 cluster (`Found PostgreSQL 14 in
/var/lib/postgresql/data, but no cluster in /var/lib/postgresql/data/19`, and
then immich fails with `getaddrinfo ENOTFOUND database`). Upstream's release
notes ask you to switch to the `-upgrade` image by hand. The bundle does this
for you:

- `build.sh` also bundles immich's `postgres:<tag>-upgrade` image, because the
  target host has no internet access.
- On an upgrade, `deploy.sh` looks into `DB_DATA_LOCATION`. If the cluster there
  is older than the bundle's PostgreSQL, it checks that the volume has room
  for a copy of the database and sets the `-upgrade` image in the compose file.
  It stops if the cluster is newer than the bundle's PostgreSQL (no
  downgrades).
- On its next start the database runs `pg_upgrade` (check with `docker compose
  logs database`), puts the new cluster in `DB_DATA_LOCATION/19` and keeps the
  old one as `DB_DATA_LOCATION/14.bak`.
- Run `deploy.sh` once more with the same options (`--skip-load` is enough).
  It finds the upgraded cluster and goes back to the plain image. Delete the
  `.bak` folder once you no longer need to roll back.

An instance that is already stuck on that error is fixed the same way: deploy
a bundle built with this version of `build.sh` over it.

### Changes to the upstream compose file

All changes live in `patches/`, separate from the scripts:

| file | applied as |
|---|---|
| [`patches/docker-compose.patch`](patches/docker-compose.patch) | unified diff, `patch -p1` against the release's `docker-compose.yml` |
| [`patches/env.additions`](patches/env.additions) | appended to the release's `example.env` |

The patch is your manual diff. The instance name and port are now variables,
so the same compose file works for every instance:

```diff
-name: immich
+name: ${INSTANCE_NAME:-immich}
-    container_name: immich_server        # (all four container_name lines)
-      - '2283:2283'
+      - '${HOST_PORT:-2283}:2283'
-      - model-cache:/cache
+      - ${MODEL_LOCATION}:/cache
-volumes:
-  model-cache:
```

`INSTANCE_NAME`, `MODEL_LOCATION` and `HOST_PORT` are set in each
instance's `.env`, and `deploy.sh --name/--port` fills them in. The build
instance uses the same patched file, so every build also tests the patch.

The patch uses one line of context, so it still applies when upstream changes
image digests or moves lines around. If it no longer applies, `build.sh` stops.
To update it:

```sh
curl -fsSLo a.yml https://github.com/immich-app/immich/releases/latest/download/docker-compose.yml
cp a.yml b.yml && $EDITOR b.yml
diff -U1 --label a/docker-compose.yml --label b/docker-compose.yml a.yml b.yml > patches/docker-compose.patch
```

**Offline adjustment, not part of the patch:** the bundle's compose file also
has the `@sha256:` digests removed from the valkey and postgres images, because
the digests change with every release. `docker load` doesn't restore repo
digests with the classic image store, so compose would otherwise try to pull
the images. The digests are verified when the images are pulled during the
build and are recorded in `images.txt` and `manifest.json`.

## Upload

Copy `config.env.example` to `config.env` and set `UPLOAD_TARGET`:

```sh
UPLOAD_TARGET=user@host:/srv/immich-bundle/      # rsync (or scp)
UPLOAD_TARGET=https://files.example.org/immich/   # HTTP PUT via curl
UPLOAD_CURL_OPTS="--user uploader:secret"
UPLOAD_TARGET=/mnt/share/immich-bundle           # local / mounted directory
```

Then use `./build.sh --upload`, or `./upload.sh dist/immich-bundle-v3.0.1.tar*`.

## Your own private builds on GitHub

How to create your copy is described in the [Quick start](#quick-start). From
then on, it checks for a new immich release every night and builds it
automatically. Only you can see the repository and its releases. To give
someone else access to your bundles, you would have to add them as a
collaborator. Check the [licence note](#why-there-are-no-bundles-to-download)
first.

### Updates

**You are notified automatically.** The workflow
[`upstream.yml`](.github/workflows/upstream.yml) checks every day whether the
`main` branch of `mrwiora/immich-bundle` has changed. If so, it opens an issue
in your copy with the list of commits and files. GitHub notifies you about it
as long as you *watch* your copy and have notifications turned on
(*Settings → Notifications* in your account). If you don't want this, turn it off under
*Actions → Upstream changes → ⋯ → Disable workflow*.

**What to do when such an issue arrives** depends on the `uses:` line in your
`.github/workflows/build.yml`:

| `uses:` | which scripts are used | what to do |
|---|---|---|
| `mrwiora/immich-bundle/.github/workflows/bundle.yml@main` (default) | always the current ones | Nothing, the next build uses them. Exception: if the issue lists `build.yml` or `upstream.yml`, copy that file's new content into your copy |
| `mrwiora/immich-bundle/.github/workflows/bundle.yml@<commit sha>` | the version you have reviewed | Review the changes, then replace the commit SHA |
| `./.github/workflows/bundle.yml` | the scripts and `patches/` in your own copy | Bring in the changes yourself, see below |

With the default, code from this repository runs with write access to your copy
and with the upload secrets you set, and changes to it take effect without your
review. Use a commit SHA if you don't want that. Use your own copy of the
scripts if you change them or `patches/`, or for a self-hosted runner.

To bring all files of your own copy up to date:

```sh
git clone https://github.com/YOU/immich-bundle && cd immich-bundle
git fetch https://github.com/mrwiora/immich-bundle main
git checkout FETCH_HEAD -- .
git diff --cached          # this also replaces your own changes: check them here
git commit -m "Update from upstream" && git push
```

To undo the replacement of a single file before committing, e.g. your `uses:`
line: `git checkout HEAD -- .github/workflows/build.yml`.

**Without a copy on GitHub**, subscribe to the
[feed of the `main` branch](https://github.com/mrwiora/immich-bundle/commits/main.atom)
in a feed reader, and update your clone with `git pull`.

### Costs

Builds in a private repository use the Actions minutes included in
your GitHub plan, and the hosted runner is smaller than in a public repository
(2 instead of 4 CPUs). If it is too small, use a
[self-hosted runner](#github-hosted-or-self-hosted-runner).

## Automated builds (GitHub Actions)

[`.github/workflows/build.yml`](.github/workflows/build.yml) runs every night
and calls [`bundle.yml`](.github/workflows/bundle.yml), which builds a bundle
only when a new immich release exists.

- **Record of built versions:** each built version gets a release in this
  repository with the same tag (e.g. `v3.0.1`). A version that already has a
  release is skipped.
- **Release files:** the release holds `manifest.json`, the patched
  `docker-compose.yml`, `example.env`, the checksums and the bundle itself.
  The bundle is only attached if the repository is **private** (see
  [why](#why-there-are-no-bundles-to-download)). In a public repository it is left out automatically.
  Release assets are limited to 2 GiB each, so the bundle is split into
  `.part-NN` files. Put it back together with:
  `cat immich-bundle-vX.Y.Z.tar.part-* > immich-bundle-vX.Y.Z.tar`.
- **Upload:** if `UPLOAD_TARGET` is set, the bundle is also sent to your server.
- **Manual runs:** *Actions → Build bundle → Run workflow* builds any version.
  Tick `force` to rebuild a version that already has a release.
- **Branches:** a manual run can also
  [build from a repository and branch](#build-from-a-repository-and-branch).
  The result is published as a pre-release. Each new commit gets its own, so
  delete the ones you no longer need.

[`.github/workflows/check.yml`](.github/workflows/check.yml) runs on every
push and pull request. It runs shellcheck and checks that `patches/` still
applies to the latest immich compose file (`ci/check-patch.sh`). It also
checks that the scripts run without GitHub: no `gh` calls, and `build.sh`
works with the Actions environment cleared. This check needs no Docker daemon.

Settings (*Settings → Secrets and variables → Actions*):

| name | kind | purpose |
|---|---|---|
| `BUILD_RUNNER` | variable | runner label, default `ubuntu-latest`; `immich-bundle` for the self-hosted runner below |
| `RELEASE_BUNDLE` | variable | `false`: don't attach the bundle parts to the release (never attached in a public repository) |
| `UPLOAD_TARGET` | secret | `user@host:/path/`, `https://…/` or a mounted path (see [Upload](#upload)) |
| `UPLOAD_SSH_KEY` | secret | private key for rsync/scp targets |
| `UPLOAD_KNOWN_HOSTS` | secret | `ssh-keyscan <host>` output for rsync/scp targets |
| `UPLOAD_CURL_OPTS` | secret | extra curl options for https targets |

### GitHub-hosted or self-hosted runner

GitHub's `ubuntu-latest` runners come with Docker and Docker Compose, so the
workflow should run there without a server of your own. The workflow first
frees about 30 GB of preinstalled software, because a build needs roughly
30–40 GB of disk. The bundle is built for the runner's architecture, which is
x86_64.

Use a self-hosted runner if the hosted one runs out of disk or time, or if you
want to upload into your internal network. **Use Debian, not Arch Linux.**

- **Docker:** Docker publishes official `docker-ce` packages for Debian. Arch
  only has community packages that follow its rolling updates.
- **Actions runner:** the runner's `installdependencies.sh` supports
  Debian/Ubuntu (and RHEL, SUSE). Arch isn't supported.
- **Maintenance:** Debian stable changes little between releases, which suits
  an unattended build machine. A rolling distribution can break Docker or the
  runner with any update.

Set up a fresh Debian 12 or 13 machine as root with a registration token from
*Settings → Actions → Runners → New self-hosted runner*:

```sh
git clone https://github.com/OWNER/REPO && cd REPO
./ci/setup-runner-debian.sh --url https://github.com/OWNER/REPO --token <TOKEN>
```

Then set the variable `BUILD_RUNNER=immich-bundle`. In a copy created from the
template, also change the `uses:` line in `.github/workflows/build.yml` to
`./.github/workflows/bundle.yml`, because GitHub doesn't let a workflow from
another owner's repository use your self-hosted runners. The script does four
things:

- installs Docker from `download.docker.com`
- installs the build tools, including `gh`
- creates a `ghrunner` user in the `docker` group
- registers the runner as a systemd service with the label `immich-bundle`

Use a dedicated machine or VM. The workflow deletes the images it pulled after
each build, but it leaves images that containers are using.
