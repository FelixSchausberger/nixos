# The Rex Annotate module, vendored from `plannotator-tui rex install --print`
# at the pinned 0.21.1. The generator is not used at build time because upstream
# launch() forwards the raw pane block into Rex's session position, where only a
# namespaced full block ID resolves; the shortcut then fails at its first Rex
# call while the same command run by hand succeeds. Building the module here also
# keeps `plannotator-tui rex install` from reintroducing the raw form, and the
# review-workflow check asserts the normalization is present.
{
  pkgs,
  plannotator-tui,
}:
pkgs.runCommand "plannotator-annotate.lua" {} ''
  cp ${./annotate.lua} $out
  substituteInPlace $out --replace-fail '@BIN@' '${plannotator-tui}/bin/plannotator-tui'
''
