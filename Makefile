# Ein Einstieg fuer beide Haelften des Projekts. `make` zeigt die Ziele.
.DEFAULT_GOAL := help
.PHONY: help setup web serve dev test lint check swift-test clean lhm easymocap-setup easymocap vergleich-vorbereiten vergleich

help: ## Ziele anzeigen
	@grep -E "^[a-z-]+:.*## " $(MAKEFILE_LIST) | awk -F ":.*## " '{printf "  make %-11s %s\n", $$1, $$2}'

setup: ## Python-Umgebung und npm-Pakete installieren, Seiten bauen
	uv sync
	cd web && npm ci
	$(MAKE) web

web: ## Seiten nach web/dist bauen (liefert der Server aus)
	cd web && npm run build

serve: web ## Seiten bauen und Server starten: http://127.0.0.1:8931
	uv run splattwin serve

dev: ## Entwickeln: Python-Server und Vite mit Neuladen (Adresse zeigt Vite)
	@trap 'kill 0' EXIT; uv run splattwin serve & cd web && npm run dev

test: ## Tests: Python und Web
	uv run pytest python
	cd web && npm test

lint: ## Lint, Format, Typen und erzeugte Vertragstypen pruefen
	uv run ruff check python
	uv run ruff format --check python
	cd web && npm run lint && npm run typecheck && npm run check:contracts

check: lint test ## Alles, was auch die CI prueft

swift-test: ## Tests der App (Swift-Paket)
	cd app/Kit && swift test

lhm: ## RunPod (poddo): Avatar aus Fotos, make lhm FOTOS=<ordner> [NAME=<name>]
	@test -n "$(FOTOS)" || { echo "make lhm FOTOS=<ordner mit fotos> [NAME=<name>]"; exit 1; }
	poddo run lhm "$(FOTOS)" $(NAME)

# --- Versuche (nicht Teil des gezeigten Stands, siehe project-documentation/versuche.md) ---

easymocap-setup: ## Versuch: EasyMocap fuer das Tracking mit zwei Kameras einrichten (data/tools/easymocap)
	bash scripts/easymocap-live/setup.sh

easymocap: ## Versuch: EasyMocap-Server fuer die Mac-App starten (zwei Kameras): ws://127.0.0.1:8766
	data/tools/easymocap/.venv/bin/python scripts/easymocap-live/server.py

vergleich-vorbereiten: ## Versuch: drei Kameras vorbereiten, make vergleich-vorbereiten NAME=<name> FELD=<m>
	@test -n "$(NAME)" -a -n "$(FELD)" || { echo "make vergleich-vorbereiten NAME=<name> FELD=<feld in m>"; exit 1; }
	uv run python scripts/vergleich-3kam/vorbereiten.py data/vergleich/$(NAME) --feld $(FELD)

vergleich: ## Versuch: MediaPipe, EasyMocap, GVHMR vergleichen, make vergleich NAME=<name> [GVHMR=<posen_d10.npz>]
	@test -n "$(NAME)" || { echo "make vergleich NAME=<name> [GVHMR=<posen_d10.npz>]"; exit 1; }
	data/tools/easymocap/.venv/bin/python scripts/vergleich-3kam/auswerten.py data/vergleich/$(NAME) --video \
		$(if $(GVHMR),--gvhmr $(GVHMR))

clean: ## Gebaute Dateien loeschen (nicht data/)
	rm -rf web/dist web/.tsbuild
