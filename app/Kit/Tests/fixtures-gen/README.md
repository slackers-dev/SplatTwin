# Golden-Fixtures

Die Swift-Tests vergleichen den Port in `SplattwinKit` mit festen Ergebnissen des TypeScript-Codes.

| Fixture | Erzeugt von | Stand |
|---|---|---|
| `live-frames.json` | `live.ts` (kodiert mit `web/src/live/protocol.ts`) | lässt sich neu erzeugen: `cd web && npx vite-node ../app/Kit/Tests/fixtures-gen/live.ts` |
| `../SplattwinKitTests/Fixtures/core-math/` | `core-math.ts` | eingefroren |
| `../SplattwinKitTests/Fixtures/core-body/` | `core-body.ts` | eingefroren |
| `../SplattwinKitTests/Fixtures/tracker/` | `tracker.ts` | eingefroren |

**Eingefroren** heisst: Der TypeScript-Code, aus dem diese Zahlen stammen (Tracking im Browser,
`web/src/core` und `web/src/tracking`), ist seit Entscheidung 0016 nicht mehr im Repo. Die Fixtures bleiben
als Regressionstest für den Swift-Code. Die Generatoren und der Prototyp liegen im Git-Tag
`browser-prototyp`:

```sh
git show browser-prototyp:app/Kit/Tests/fixtures-gen/tracker.ts
```

Ändert sich das Verhalten des Swift-Codes mit Absicht, werden die betroffenen Tests und Fixtures von Hand
angepasst (oder durch Tests mit eigenen erwarteten Werten ersetzt), nicht mehr aus TypeScript neu erzeugt.
