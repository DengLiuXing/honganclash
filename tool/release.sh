#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/.." && pwd)"
cd "$root"

mode=""
want_version=""
rebuild=0
do_push=0
remote=origin
assume_yes=0
dry_run=0

usage() {
  cat <<'EOF'
Usage: tool/release.sh <pre|stable> [options]

  pre                Tag the next vX.Y.Z-honganBeta.0.0.N prerelease on HEAD,
                     no commit.
  stable             Write the changelog, pause for edits, commit it, and
                     tag vX.Y.Z-honganBeta.

The app version tracks the imported upstream snapshot in .upstream-version, so
--version must equal it; the fork build takes the build number from
pubspec.yaml, which tool/bump_version.sh advances on every release.

Options:
  --version X.Y.Z    Target app version. Must equal .upstream-version.
  --rebuild          With pre: tag vX.Y.Z-honganBeta.0.0.N+M, rebuilding the
                     newest prerelease N instead of starting N+1.
  --push             Push the branch and the tag once the local steps pass.
  --remote NAME      Remote to push to (default origin).
  --yes              Skip the confirmation prompt and the changelog pause.
  --dry-run          Report the plan and exit without changing anything.
  -h, --help         Show this help.

Examples:
  tool/release.sh pre --push            # v0.9.4-honganBeta.0.0.2
  tool/release.sh pre --rebuild --push  # v0.9.4-honganBeta.0.0.2+1 after a fix
  tool/release.sh stable --push         # v0.9.4-honganBeta
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

while (($#)); do
  case "$1" in
    pre | stable)
      [[ -z "$mode" ]] || die "mode given twice: $mode and $1"
      mode="$1"
      ;;
    --version)
      shift || die "--version needs a value"
      want_version="$1"
      ;;
    --version=*) want_version="${1#*=}" ;;
    --rebuild) rebuild=1 ;;
    --push) do_push=1 ;;
    --remote)
      shift || die "--remote needs a value"
      remote="$1"
      ;;
    --remote=*) remote="${1#*=}" ;;
    --yes | -y) assume_yes=1 ;;
    --dry-run) dry_run=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown argument: $1"
      ;;
  esac
  shift
done

[[ -n "$mode" ]] || {
  usage >&2
  exit 64
}

if [[ -n "$want_version" && ! "$want_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  die "--version must look like 0.8.97, got: $want_version"
fi

pubspec_version() {
  sed -n 's/^version: \([0-9]*\.[0-9]*\.[0-9]*\).*/\1/p' pubspec.yaml
}

if ! git diff --quiet || ! git diff --cached --quiet; then
  die "working tree has uncommitted changes; commit or stash them first"
fi

branch="$(git rev-parse --abbrev-ref HEAD)"
[[ "$branch" != "HEAD" ]] || die "detached HEAD; check out a branch first"
if [[ "$branch" != "main" ]]; then
  echo "note: releasing from '$branch', not main. CI triggers on the tag, so"
  echo "      this publishes '$branch' while main stays behind."
fi

current="$(pubspec_version)"
[[ -n "$current" ]] || die "could not read the version from pubspec.yaml"

bumped=0
version="${want_version:-$current}"
if [[ -r "$root/.upstream-version" ]]; then
  upstream="$(tr -d '[:space:]' <"$root/.upstream-version")"
  [[ "$version" == "$upstream" ]] ||
    die "app version $version must equal .upstream-version ($upstream); tool/check_fork_version.sh would reject the tag"
fi

base="v$version-honganBeta"
if [[ "$mode" != "stable" ]]; then
  # The last number counts fork patches across every upstream snapshot
  # (.0.0.2, .0.0.3, .0.0.4, .0.0.5, ...), so a new X.Y.Z never reuses a number.
  last="$(git tag --list 'v*-honganBeta.0.0.*' |
    sed -n 's/^v[0-9]*\.[0-9]*\.[0-9]*-honganBeta\.0\.0\.\([0-9]*\)\(+[0-9]*\)\{0,1\}$/\1/p' |
    sort -n | tail -1)"
  if ((rebuild)); then
    current="$(git tag --list "$base.0.0.*" |
      sed -n "s/^$base\.0\.0\.\([0-9]*\)\(+[0-9]*\)\{0,1\}$/\1/p" | sort -n | tail -1)"
    [[ -n "$current" ]] || die "no $base.0.0.N to rebuild; run without --rebuild first"
    builds="$(git tag --list "$base.0.0.$current+*" |
      sed -n "s/^$base\.0\.0\.$current+\([0-9]*\)$/\1/p" | sort -n | tail -1)"
    tag="$base.0.0.$current+$(((${builds:-0}) + 1))"
  else
    tag="$base.0.0.$(((${last:-1}) + 1))"
  fi
else
  ((rebuild == 0)) || die "--rebuild only applies to pre"
  git rev-parse -q --verify "refs/tags/$base" >/dev/null &&
    die "$base is already tagged; bump .upstream-version for a new release"
  tag="$base"
fi

rewritten=""
if ((bumped)) && [[ "$mode" == "stable" ]]; then
  rewritten=' (pubspec will be rewritten)'
fi

echo
echo "mode      : $mode"
echo "branch    : $branch"
echo "version   : $current -> $version$rewritten"
echo "tag       : $tag"
if [[ "$mode" != "stable" ]]; then
  echo "changelog : rendered by CI from build --unreleased; nothing committed"
  echo "publishes : GitHub prerelease with artifacts and SHA256SUMS, Telegram link"
else
  echo "changelog : CHANGELOG.md + changelog.json regenerated and committed"
  echo "publishes : GitHub release with artifacts, SHA256SUMS, Homebrew cask, Telegram link"
fi
echo "push      : $([[ $do_push == 1 ]] && echo "yes, to $remote" || echo 'no (printed at the end)')"
echo

committed=0
restore() {
  ((committed)) && return 0
  git checkout -- pubspec.yaml changelog.json CHANGELOG.md 2>/dev/null || true
}
trap restore EXIT

if ((bumped)); then
  sed -i.bak "s/^version: [0-9]*\.[0-9]*\.[0-9]*/version: $version/" pubspec.yaml
  rm -f pubspec.yaml.bak
fi

echo "--- release notes for $tag ---"
if build_error="$(dart run tool/changelog.dart build --unreleased 2>&1 >/dev/null)"; then
  dart run tool/changelog.dart render release 2>/dev/null |
    sed -n '/changelog:begin/,/changelog:end/p' | sed '1d;$d'
else
  echo "(preview unavailable: 'build --unreleased' failed)"
  printf '%s\n' "$build_error" | sed 's/^/  /'
fi
git checkout -- changelog.json 2>/dev/null || true
echo "--- end of notes ---"
echo

if ((dry_run)); then
  echo "dry run: nothing was changed."
  exit 0
fi

# A dry run leaves the tree untouched, so the build number only moves here.
tool/bump_version.sh minor

if ((assume_yes == 0)); then
  if [[ ! -r /dev/tty ]]; then
    die "no terminal to confirm on; pass --yes to run unattended"
  fi
  while true; do
    read -r -p "Proceed with $tag? [y/n] " reply </dev/tty ||
      die "no answer read; pass --yes to run unattended"
    case "$reply" in
      [yY] | [yY][eE][sS]) break ;;
      [nN] | [nN][oO])
        echo "Cancelled. Nothing was changed."
        exit 0
        ;;
      *) echo "Please answer y or n." ;;
    esac
  done
fi

if [[ "$mode" == "stable" ]]; then
  dart run tool/changelog.dart release --version "$version"
  if ((assume_yes == 0)); then
    echo
    echo "changelog.json now holds the $tag notes. Edit their wording, merge"
    echo "entries with \"merges\" or leave commits out with \"omit\" (see"
    echo ".agents/skills/release/SKILL.md), then press Enter; Ctrl-C undoes the release."
    while true; do
      read -r <"/dev/tty" || die "no answer read; pass --yes to run unattended"
      dart run tool/changelog.dart markdown &&
        dart run tool/changelog.dart verify &&
        break
      echo "Fix changelog.json, then press Enter again; Ctrl-C undoes the release."
    done
  else
    dart run tool/changelog.dart verify
  fi
  echo
  git --no-pager diff --stat -- CHANGELOG.md changelog.json pubspec.yaml
  echo
  git add CHANGELOG.md changelog.json pubspec.yaml
  git commit -m "chore(release): v$version"
  committed=1
elif ! git diff --quiet -- pubspec.yaml; then
  # CI raises its clock-based build number above the committed one, so this bump
  # only keeps pubspec moving; committing it keeps the working tree clean.
  git add pubspec.yaml
  git commit -m "chore: bump version to $(sed -n 's/^version: //p' pubspec.yaml)"
  committed=1
fi

git tag "$tag"
echo "tagged $tag at $(git rev-parse --short HEAD)"

if ((do_push)); then
  git push "$remote" "$branch"
  git push "$remote" "$tag"
  echo "pushed $branch and $tag to $remote"
else
  echo
  echo "Nothing was pushed. To publish:"
  echo "  git push $remote $branch && git push $remote $tag"
fi
