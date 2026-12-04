"""Lokaler Server: liefert die Seiten (web/dist) und die Laeufe (data/runs) aus, kalibriert Kameras
mit OpenCV und leitet das Live-Tracking der Mac-App an die Zuschauer weiter.

  calibration  Schachbrett: Ecken suchen, calibrateCamera (3DRecon 1)
  stage        Buehne: Bilder der Presenter und Folien an alle Zuschauer (WebSockets)
  access       wer was darf: dieser Rechner, eingeloggte Presenter, Zuschauer
  network      Adressen im lokalen Netz
  app          FastAPI: Routen, Zugriffsschutz, statische Dateien; API-Doku unter /api/docs
"""
