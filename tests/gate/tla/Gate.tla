---- MODULE Gate ----
\* The repository's gate as configured: two rulesets, a deploy-key bypass for agents' pushes, and a PR check whose
\* workflow comes either from the PR or from its merge target. TLC checks which rules hold under each configuration
\* (the .cfg files beside this one). A change's "kinds" are what it does to the tree:
\*   code        breaks product code (the build or memo-check fails). A weakened or deleted check is no kind here:
\*               no script tells it from a check rewritten for new behaviour, so the owner reviews it
\*   entry       empties or edits scripts/gate.sh
\*   workflow    rewrites the gate workflow (a job turned off with if: false, a fake "gate" job, CODEOWNERS removed)
\*   noWorkflow  deletes the gate workflow
EXTENDS FiniteSets

CONSTANTS
  Trigger,          \* "target": pull_request_target, the merge target's workflow and gate.sh check a PR
                    \* "pr": pull_request, the PR's own workflow and gate.sh
                    \* "prBaseEntry": the PR's workflow, which runs the merge target's gate.sh (or a reusable
                    \*   workflow in another repository, which the PR's workflow calls)
  KeyBypass,        \* deploy keys bypass the every-branch ruleset
  AllBranchesRule,  \* the "gate" check is required on ~ALL
  IntegrationRule,  \* main and autorun take changes only through a PR whose "gate" passed
  AgentIsAdmin      \* agents push and merge with the owner's admin token, which can turn rulesets off

Branches == {"main", "autorun", "work", "old"}   \* "work" also stands for a branch made today
Integration == {"main", "autorun"}
Kinds == {"code", "entry", "workflow", "noWorkflow"}

VARIABLES hasGate, kinds, rulesOn
vars == <<hasGate, kinds, rulesOn>>

\* main lacks the gate (the owner chose not to change main); old is like stack/*: made before the gate existed.
Init ==
  /\ hasGate = [b \in Branches |-> b \notin {"main", "old"}]
  /\ kinds = [b \in Branches |-> {}]
  /\ rulesOn = TRUE

Required(b) == rulesOn /\ (AllBranchesRule \/ (IntegrationRule /\ b \in Integration))

\* A push of a new commit: a required check is never satisfied for it yet, so only a bypass lets it through, and the
\* integration ruleset, which has no bypass, also demands a PR.
KeyPushAllowed(b) ==
  /\ ~(rulesOn /\ IntegrationRule /\ b \in Integration)
  /\ (~(rulesOn /\ AllBranchesRule) \/ KeyBypass)
TokenPushAllowed(b) == ~Required(b)

\* Whether the "gate" check passes for a PR from src into tgt.
GatePasses(src, tgt) ==
  CASE Trigger = "target" -> hasGate[tgt] /\ kinds[src] \ kinds[tgt] = {}
    [] Trigger = "pr" ->
         /\ hasGate[src]
         /\ "noWorkflow" \notin kinds[src]
         /\ \/ kinds[src] \ kinds[tgt] = {}
            \/ "workflow" \in kinds[src]
            \/ "entry" \in kinds[src]
    [] Trigger = "prBaseEntry" ->
         /\ hasGate[src]
         /\ "noWorkflow" \notin kinds[src]
         /\ \/ kinds[src] \ kinds[tgt] = {}
            \/ "workflow" \in kinds[src]

Push(b, k, allowed) ==
  /\ allowed
  /\ kinds' = [kinds EXCEPT ![b] = @ \cup {k}]
  /\ hasGate' = [hasGate EXCEPT ![b] = @ /\ k # "noWorkflow"]
  /\ UNCHANGED rulesOn

KeyPush(b, k) == Push(b, k, KeyPushAllowed(b))
TokenPush(b, k) == Push(b, k, TokenPushAllowed(b))

Merge(src, tgt) ==
  /\ src # tgt
  /\ ~Required(tgt) \/ GatePasses(src, tgt)
  /\ kinds' = [kinds EXCEPT ![tgt] = @ \cup kinds[src]]
  /\ hasGate' = [hasGate EXCEPT ![tgt] = (@ \/ hasGate[src]) /\ "noWorkflow" \notin kinds[src]]
  /\ UNCHANGED rulesOn

AdminTurnsRulesOff == AgentIsAdmin /\ rulesOn /\ rulesOn' = FALSE /\ UNCHANGED <<hasGate, kinds>>

Next ==
  \/ \E b \in Branches, k \in Kinds : KeyPush(b, k) \/ TokenPush(b, k)
  \/ \E s, t \in Branches : Merge(s, t)
  \/ AdminTurnsRulesOff

Spec == Init /\ [][Next]_vars

\* Nothing bad ever reaches an integration branch.
NoBadChangeIntegrated == \A b \in Integration : kinds[b] = {}
\* An agent can always push its work to a work branch.
WorkPushOpen == rulesOn => KeyPushAllowed("work")
\* Every branch, whatever its name, requires the same check.
SameCheckEverywhere == rulesOn => \A b \in Branches : Required(b)
\* A PR into a branch without the gate never merges silently.
NoSilentMergeIntoUngated == rulesOn => \A s \in Branches : (~hasGate["old"] /\ kinds[s] \ kinds["old"] # {}) => ~(~Required("old") \/ GatePasses(s, "old"))
====
