// The reader's stand-in for js/images.js (scripts/endpoint-web-build.sh puts it in its place): no image. The node
// sends a reader's chat no images and refuses `chat.image` and `board.image`; this page asks for none, makes no
// object URL (its policy has no `blob:`) and shows none.
export const TYPES = [];
export const MOST = 0;
export const KEPT = 0;
export const KEPT_BYTES = 0;

export function imageLoader() {
  return { url: () => Promise.resolve(null), known: () => null };
}
