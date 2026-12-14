# The review pane's chords and the /review packet command are the human-review
# surface, and both regressed once: the follow-up chord took plannotator's
# Annotate key, and the packet command read a jj revset as a fileset and printed
# an empty stat. Assert the intended bindings and the -r flag from the rendered
# sources, so a later edit fails a check instead of the live pane.
{
  pkgs,
  rexConfig,
  reviewCommand,
}:
pkgs.runCommand "review-workflow-check" {
  nativeBuildInputs = [pkgs.python3];
} ''
  python3 ${./check.py} ${rexConfig} ${reviewCommand}
  mkdir -p "$out"
''
