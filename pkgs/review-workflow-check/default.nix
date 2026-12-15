# The review pane's chords, the /review packet command and the orchestrator's
# review flow are the human-review surface, and each regressed once: the
# follow-up chord took plannotator's key, the packet command read a jj revset as
# a fileset, and the orchestrator opened the review layer itself. Assert the
# intended wiring from the rendered sources, so a later edit fails a check
# instead of the live pane.
{
  pkgs,
  rexConfig,
  rexModule,
  reviewCommand,
  orchestratorPrompt,
  annotateModule,
}:
pkgs.runCommand "review-workflow-check" {
  nativeBuildInputs = [pkgs.python3];
} ''
  python3 ${./check.py} ${rexConfig} ${reviewCommand} ${orchestratorPrompt} ${annotateModule} ${rexModule}
  mkdir -p "$out"
''
