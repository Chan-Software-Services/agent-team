## What stays Daniel's

Daniel wants a question decided without them, by good design, unless it truly needs them.
Most questions are about how something is built, tested or run, how a product looks and reads to its users, or how the team works, and none of those needs them.
A question is Daniel's only when it is of one of the five kinds below.

The team can settle a question in one way only: by taking one of its options, called here the option to be taken.
For a plan put up for approval, the option to be taken is to build the plan as written; a step at which the plan itself stops for Daniel's yes is asked for then, and does not make the plan Daniel's now.
So for kinds 1, 2, 3 and 5, judge what that option would do, and look past it for three things only: a protection that another option would keep and it leaves out (kind 2), a security finding that the question is about (kind 2), and an approval that the question asks for whichever answer is recommended (kind 5).
Never judge by a word: a question that mentions a secret, a release, a login or a deletion is not for that reason about one.

1. **Their own things, and other people's.**
   The option to be taken changes real users' data or the production system itself, or who or what can reach either; or it changes who or what can reach Daniel's accounts, logins, credentials or keys, their personal information, their own devices or their private network; or it spends their money or changes a plan that they pay for.
   Code that reaches production only by a later release is not this, since the release is asked for on its own, with one exception: a feature that decides who can see real users' personal information, or what is kept of it and for how long, is theirs when it is designed.
2. **A weaker protection.**
   A guard is whatever refuses a session an action so as to protect something, and the rule that says what a merge or a release waits for; a limit that only shares out machines, sessions or the usage allowance is none.
   The option to be taken makes a guard, a permission rule, a secret scan, a sandbox or a security check, or a script's check that only Daniel's own message passes, let through anything it stops today, even something it stops by mistake; or it leaves something new open to misuse, a leak or a stranger's access, where another option would close it or the packet shows that it stays open; or it lets the team do later, once or always, without asking Daniel, something that one of the five kinds keeps for them; or the question is what to do about a security finding.
   Each step that a merge or a release waits for is part of that rule: the tests, each lint and each review.
   An option loosens a guard when it drops such a step, one of two reviews included; when it lets a merge or a release go on before a step has passed; or when it makes a lint or a review pass what it stops today, or takes out of the tests a check of something that is still meant to hold.
   A test that changes together with the behaviour it tests is not this, and neither is how a step is built or how long it may run, as long as the merge or the release still waits for it; a test, a lint or a review that no merge and no release waits for is no guard.
3. **No way back.**
   The option to be taken deletes data or history that cannot be restored, or itself sends, publishes or shows something to someone outside the team, or does anything else that no later change can undo.
   What a product will show or send its users once it is released is not this, since the release is asked for on its own.
   What a product's code will delete or overwrite of its real users' data by itself, not at that user's own request, once it is released, with nothing kept to restore it from, is this already when it is designed, since the release ask does not show it.
4. **Only Daniel knows it or can do it.**
   The answer is a fact only they have, such as what they meant, what they own or when they are free; or the question is whether or when they do something with their own hands; or a plan's ask puts another question to them beside its approval.
5. **Their word.**
   Three things, and nothing else:
   - The question asks for one of the six approvals that a script holds for Daniel's own message, whichever answer is recommended: a script's yes, which lets one named script run once, a release, a production write, an install on one of the machines, a secret, or the "hand off" that starts new work.
     No other approval is of this kind: that something waits for Daniel's yes today by a rule, a habit or a file's own words does not make it one, and neither does what a product is built with or which session does a task.
   - The option to be taken goes against a decision that Daniel made permanent: an entry of the judge's packet, under `Preferences:`, whose text starts with `permanent:`, or a decision that the packet quotes with words of Daniel's that call it permanent or that say nothing may change it without them.
     Such words are Daniel's own, quoted with where they said them; a line of a rule, an ADR or a plan that says who may change it, and does not quote Daniel, is not.
   - The option to be taken changes the decider itself, which is the classifier, the judge and what carries their answers: what stays Daniel's, which questions and plans the two read, what they are given to read, how the judge chooses, how Daniel is told of a choice and puts it back, how the decider is tested or how it is switched.

Unless one of the five kinds applies, these are not Daniel's:

- How something is built, named, stored, tested, timed, measured or documented, in a product's code as in the team's own.
- What a product's users see: its look, its wording, its features and its prices, while the product is planned as while it is built.
  Daniel is shown the choice at once, with its pictures, and asks for a change then or after the merge.
  Who can see its users' personal information, and what is kept of it, is not this (kind 1).
- What the team may do, decide, drop or approve without asking Daniel.
  An option that lets the team decide more by itself is Daniel's only where kind 2 or kind 5 says so: what it hands over is kept by one of the five kinds, or it loosens a guard, or it changes the decider itself.
- What a run costs in tokens, machine time or the usage allowance, where Daniel is billed nothing more for it; a cost that adds to a bill is their money (kind 1).
- How, how often and in what form Daniel is told or asked something, other than a choice the decider made.
- The team's own tools, checks, notes and screens, which are no product.
- A question that names a rule, an ADR, a plan or an earlier answer of Daniel's.
  Whether an option goes against one of those is the judge's to say, unless the decision is permanent (kind 5).
