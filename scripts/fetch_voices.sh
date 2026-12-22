#!/bin/zsh
# Downloads the Supertonic 3 speech model (about 120 MB, not in git) into App/Voices/Supertonic, where the app build
# picks it up. The revision is pinned and every file is checked. Does nothing if all files are there.
set -euo pipefail
cd "$(dirname "$0")/.."
REVISION=2b5b939dfa1bca362c5212dcafeb8aadde90b1bc
SOURCE="https://huggingface.co/FluidInference/supertonic-3-coreml/resolve/$REVISION"
SUMS="$PWD/scripts/voices.sha256"
TARGET=App/Voices/Supertonic
mkdir -p "$TARGET"
cd "$TARGET"

while read -r sum file; do
  if [[ -f "$file" ]] && echo "$sum  $file" | shasum -a 256 -c --status; then continue; fi
  remote="$file"
  [[ "$file" == VectorEstimator* ]] && remote="VectorEstimatorVariants/$file"
  mkdir -p "$(dirname "$file")"
  curl -sSfL --retry 3 -o "$file.download" "$SOURCE/$remote"
  if ! echo "$sum  $file.download" | shasum -a 256 -c --status; then
    rm "$file.download"; echo "Checksum mismatch: $file"; exit 1
  fi
  mv "$file.download" "$file"
  echo "$file"
done < "$SUMS"
