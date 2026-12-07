# Evidence for bug fixes

Read before changing runtime code for a bug. These are the detailed requirements
from the global working agreements; loading them only for relevant tasks does not
make them optional.

Treat existing code, comments, mocks, and previous agent conclusions as hypotheses,
not evidence of intended behavior.

Before fixing a bug:

- State the affected behavior and the assumption behind the failure. Identify a
  concrete counterexample that would falsify that assumption.
- Establish expected behavior from independent evidence: user requirements,
  official contracts/source, or redacted real observations. If evidence is missing,
  label the uncertainty instead of inventing a contract.
- Write a regression test and observe it fail before changing runtime code.
  Exercise the relevant real boundary; do not derive expected responses solely
  from our implementation, types, submitted requests, or existing mocks.
- Check other paths that interpret the same state, including lifecycle and retry
  paths where applicable. Fix contradictory interpretations together within the
  requested scope, reusing existing logic where appropriate.

Before claiming completion:

- Report the assumption challenged, independent evidence, counterexample, and
  observed failing/passing test results. Keep this evidence concise and include it
  in the PR when applicable.
- Separate verified facts, hypotheses, and untested behavior. A reproduced bug is
  not automatically the proven cause of a customer incident.
- Never equate passing mocks or test counts with live compatibility. Explain what
  contract validation covers and what remains unchecked.
- Keep regression checks in the project's normal required CI path when one exists.
  Instructions and completed checklists alone are not enforcement.
