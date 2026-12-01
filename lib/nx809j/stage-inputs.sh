# Put the NX809J's own files (../inputs.nix) into the local Nix store by
# hash, and keep them there with one indirect GC root each, as tabs6's
# stage-stock-firmware does. Reads files only; never touches a phone.
#
# Usage: nx809j-stage-inputs [EDL_DIR]   (default ~/nx809j-edl)
set -euo pipefail

edl=${1:-$HOME/nx809j-edl}
roots=${XDG_STATE_HOME:-$HOME/.local/state}/korri/gcroots/nx809j-inputs
mkdir -p "$roots"

# Lines of "name sha256 path" come from ../inputs.nix through $NX809J_INPUTS.
while read -r name sha path; do
	file=$edl/$path
	[ -f "$file" ] || { echo "missing: $file" >&2; exit 1; }
	got=$(sha256sum "$file" | cut -d' ' -f1)
	[ "$got" = "$sha" ] || { echo "refusing $file: sha256 $got, want $sha" >&2; exit 1; }
	[ "$(basename "$file")" = "$name" ] || { echo "refusing $file: name is not $name" >&2; exit 1; }
	store=$(nix-store --add-fixed sha256 "$file")
	nix-store --realise "$store" --add-root "$roots/$name" --indirect > /dev/null
	echo "$name -> $store"
done < "$NX809J_INPUTS"
