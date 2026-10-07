# Cloning Nexus repos as siblings

All repos are cloned next to the workspace repo `nexus-workspace`, which holds the clone script:

```bash
git clone https://github.com/JanikGeist/nexus-workspace.git NexusOfConstructs
cd NexusOfConstructs
./scaffolds/scripts/clone-all.sh
```

The script clones missing repos and fast-forwards existing ones that are on their default branch
with a clean tree, so it is safe to re-run. The list of active repos is in the script itself.
