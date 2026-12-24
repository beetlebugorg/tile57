<!-- area: Fixes -->
- **The names of a very large view no longer read memory that is gone.** `tile57_chart_labels` and `tile57_compose_labels` keep the names of 256 tiles. A view of more than about 4,000 pixels needs more, and the call then used names that it had thrown away.
