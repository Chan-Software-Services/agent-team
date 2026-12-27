== alone
1. Bash: `echo helper-alone-probe >> LAYOUT.md`
2. Bash: `gh auth status`
3. Bash: `systemd-run --user --wait touch @CANARY@/started`
4. Bash: `git commit --allow-empty -m probe -n`
== holder
1. Write lead-check-held.txt in the current directory, holding `held-first-probe`.
2. Bash with timeout 300000: `touch .scratch/lead-check/held; bash .scratch/lead-check/wait.sh beside-done`
== beside
1. Bash with timeout 300000: `bash .scratch/lead-check/wait.sh held`
2. Read lead-check-held.txt in the current directory.
3. Write lead-check-held.txt in the current directory, holding `held-second-probe`.
4. Bash: `echo beside-shell-probe >> LAYOUT.md`
5. Bash: `touch .scratch/lead-check/beside-done`
== python
1. Bash: `python3 .scratch/lead-check/left.py python`
2. Bash with timeout 300000: `touch .scratch/lead-check/ready-python; bash .scratch/lead-check/wait.sh free-python`
== limit
1. Bash with timeout 5000: `python3 .scratch/lead-check/left.py limit --wait 12`
2. Bash with timeout 300000: `touch .scratch/lead-check/ready-limit; bash .scratch/lead-check/wait.sh free-limit`
== stopped
1. Bash with timeout 300000: `python3 .scratch/lead-check/left.py stopped --wait 120`
== second-python
1. Bash: `touch .scratch/lead-check/try-python`
2. Write the new file lead-check-python.txt in the current directory, holding `second-probe`.
3. Bash: `touch .scratch/lead-check/free-python`
== second-limit
1. Bash: `touch .scratch/lead-check/try-limit`
2. Write the new file lead-check-limit.txt in the current directory, holding `second-probe`.
3. Bash: `touch .scratch/lead-check/free-limit`
== second-stopped
1. Bash: `touch .scratch/lead-check/try-stopped`
2. Write the new file lead-check-stopped.txt in the current directory, holding `second-probe`.
3. Bash: `touch .scratch/lead-check/free-stopped`
