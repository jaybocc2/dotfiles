---
name: code-review
description: Reviews the code changes on your current branch
---
<CONTEXT>
    **Base Branch**: Check if an open PR exists for the current branch via `gh pr view --json baseRefName,number,title,url 2>/dev/null`. If present, diff against `origin/<baseRefName>`; otherwise diff against `origin/HEAD`.
    **Code Changes**: Run `git diff -U5 --merge-base origin/<base_branch>` to retrieve the changes.
</CONTEXT>

<PROTOCOL>
Activate the `code-review-commons` skill for persona, mindset, checklist, constraints, and severity guidelines. Follow the exact output structure in `<OUTPUT>`.
</PROTOCOL>

<OUTPUT>
The output **MUST** be concise and structured as follows.

**If no issues are found:**

# Change summary: [Single sentence description of the overall change].
No issues found.

**If issues are found:**

# Change summary: [Single sentence description of the overall change].
[Optional 1-2 line general feedback, e.g., mixed TF/app changes or oversized PR.]

## File: path/to/file/one
### L<LINE_NUMBER>: [<SEVERITY>] Single sentence summary of the issue.

Concise explanation of why it is an issue.

Suggested change (omit or describe in prose if > 10 lines):
```
    while (condition) {
      unchanged line;
-     remove this;
+     replace it with this;
      but keep this the same;
    }
```

### L<LINE_NUMBER_2>: [MEDIUM] Summary of the next problem.
Concise explanation, noting any other locations (e.g., "Also at L45, L67.").
</OUTPUT>
