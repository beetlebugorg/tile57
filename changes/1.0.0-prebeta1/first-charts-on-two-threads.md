<!-- area: Fixes -->
- **Two threads can open the first charts of a program at the same moment.** Both filled the tables of the chart rules, and a program with no `tile57_warmup` before could stop with a fault or draw plain lines. Now the second thread waits until the first one is done. `tile57_warmup` is still good at the start of an app, as it takes the wait there.
