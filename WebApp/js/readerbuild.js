// Whether this page is the endpoint's reader build. Here, in the node's own page, it is only `?reader` on the address,
// for the mock and the tests (`/?still&reader`). In the endpoint's build this file is replaced by
// `reader/readerbuild.js`, the constant true (scripts/endpoint-web-build.sh): there no address and nothing the node
// says makes the page anything else.
export const READER = (() => {
  try { return new URLSearchParams(globalThis.location?.search || '').has('reader'); } catch { return false; }
})();
