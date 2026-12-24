#!/usr/bin/env bash
# Fails if ios/Kirora isn't exactly the kirora-ios release that Package.swift names. CI runs it,
# and so does the publish workflow. It copies that release into ios/Kirora again, then looks for
# differences from the last commit.
set -euo pipefail
cd "$(dirname "$0")/.."

package=ios/kirora_flutter/Package.swift
version="$(sed -n 's/.*kirora-ios\.git", exact: "\([^"]*\)".*/\1/p' "$package")"
if [ -z "$version" ]; then
  echo "No exact kirora-ios version found in $package" >&2
  exit 1
fi

tool/sync_kirora_ios.sh "$version"
changes="$(git status --porcelain -- ios/Kirora)"
if [ -n "$changes" ]; then
  echo "$changes" >&2
  echo "ios/Kirora is different from kirora-ios $version. Run tool/sync_kirora_ios.sh $version and commit the result." >&2
  exit 1
fi
