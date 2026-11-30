# Posen-Prior für das Tracking

Die Mac-App zieht das Skelett jedes Bild zur nächsten menschlichen Haltung (Entscheidung 0015). Das
Wissen dafür ist ein Gauss-Mischmodell über die Richtungen von Hals, Oberarmen, Unterarmen,
Oberschenkeln und Unterschenkeln im Rumpfsystem. Gelernt ist es aus der CMU Motion Capture Database.

Das Ergebnis liegt im Repo, weil es klein ist:
`app/Kit/Sources/SplattwinKit/Resources/pose-prior.json`. Neu trainieren muss man nur, wenn sich die
Merkmale ändern (Knochen, Rumpfsystem) oder wenn man andere Daten nehmen will.

## Daten

CMU Graphics Lab Motion Capture Database, <https://mocap.cs.cmu.edu>: `allasfamc.zip`, 1.08 GB, ASF/AMC,
2514 Aufnahmen von 112 Personen. Laut CMU frei nutzbar, auch in Produkten, nur nicht direkt
weiterverkaufen. Die Daten liegen nicht im Repo:

```sh
mkdir -p data/mocap/cmu && cd data/mocap/cmu
curl -LO https://mocap.cs.cmu.edu/allasfamc.zip && unzip -q allasfamc.zip
```

## Trainieren

Braucht numpy und scikit-learn, zum Beispiel in derselben Umgebung wie `scripts/mediapipe-coreml`:

```sh
python scripts/pose-prior/train.py data/mocap/cmu/all_asfamc/subjects \
    app/Kit/Sources/SplattwinKit/Resources/pose-prior.json --components 32 --step 8
```

`--step 8` nimmt jedes achte Bild (CMU filmt mit 120 Bildern pro Sekunde). Jede Pose kommt auch
gespiegelt dazu, damit links und rechts gleich behandelt werden. Höchstens 400'000 Posen gehen ins
Training, 5 % davon bleiben zum Testen. Danach `make swift-test`: `PosePriorTests` prüft, dass
natürliche Posen fast unverändert bleiben und unmögliche zurückgezogen werden.

## Merkmale

27 Werte: 9 Einheitsrichtungen in der Reihenfolge von `Bone.allCases` (`BodyConstraints.swift`), im
Rumpfsystem wie `torsoBasis` (x links der Person, y oben, z vorne). Aus den CMU-Skeletten:

| Merkmal | CMU |
|---|---|
| Schulter | Ende von `lclavicle` / `rclavicle` |
| Ellbogen, Handgelenk | Ende von `lhumerus`, `lradius` |
| Hüfte, Knie, Knöchel | Ende von `lhipjoint`, `lfemur`, `ltibia` |
| Hals | Schultermitte bis Mitte von `upperneck` und `head` (etwa Höhe der Ohren) |
