<!-- area: Fixes -->
- **JavaScript: a closed chart gives an error with its reason.** A program that used a chart after its close read memory that was free: a tap gave objects, and they were wrong. Now it says that the chart is closed, and a second close does nothing. A chart that a compositor still shows cannot be closed before it.
