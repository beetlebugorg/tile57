<!-- area: Speed -->
- **A query of a composed chart takes half the time** (#140). It made the tile below the point two times, the second time only to print text for a developer. That text now comes only with `TILE57_COMPOSE_DEBUG`. At zoom 14 a query of a harbor chart went from 27 to 13 ms.
