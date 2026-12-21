# Four-Colour Atlas

A world map for iPad, iPhone and Mac in which every country is coloured with one of
four colours and no two countries that share a land border have the same colour.

- **Flat map** (Equal Earth projection) with pinch, drag, double-tap and scroll-wheel zoom.
  Zooming in past country level switches to more detailed borders.
- **Globe** you can spin and zoom.
- **Tap a country** for its name, approximate area and neighbours; tap a neighbour to go there.
- **Capital cities** shown as dots; tap one (or a country) for the opening of its Wikipedia
  article, with its flag or a photo. Countries with more than one capital (South Africa,
  Bolivia, the Netherlands…) show each one and its role.
- **Search** countries and capitals, four palettes, 4, 5 or 6 colours, light and dark mode.
- **Works offline.** The boundaries are built into the app. About once a week, when a
  connection happens to be available, the app checks the npm registry for a newer
  world-atlas release and downloads it only if there is one. You can also check by hand
  in Settings.

## Building

You need Xcode 16 or later (the project uses Xcode's folder-synchronised groups).

1. Get the code:

   ```sh
   git clone https://github.com/AI-Viber/FourColourAtlas
   ```

   The map data (`countries-50m.json`, `countries-10m.json`) and capitals (`places.json`) are
   already in `FourColourAtlas/MapData/`. To refresh the boundaries by hand, run
   `./scripts/fetch-map-data.sh`; the app also checks for newer boundaries by itself.

2. Open `FourColourAtlas.xcodeproj`.
3. Signing is set to team `Z6LUD7Y3JS`. To use another team:
   click the blue **FourColourAtlas** project icon at the top of the left sidebar
   (⌘1 shows the sidebar), choose **FourColourAtlas** under **TARGETS**, then the
   **Signing & Capabilities** tab across the top of the editor.
4. Pick a destination (**My Mac**, an iPad or iPhone simulator, or a connected device) and press **Run**.

## How it's put together

| Folder | What's there |
| --- | --- |
| `App/` | The app entry point |
| `Map/` | Reading TopoJSON, the Equal Earth projection, spherical maths, and the colouring algorithm |
| `Model/` | `MapModel` (state, settings, search), `MapDataStore` (offline data and update checks), palettes and themes |
| `Views/` | The flat map (SwiftUI `Canvas`), the globe (SceneKit), the search box, country card and settings |
| `MapData/` | The bundled boundary files written by `scripts/fetch-map-data.sh` |

**Colouring.** Countries that share an outline segment in the TopoJSON are neighbours.
The colours come from DSatur with backtracking: the country with the most
differently-coloured neighbours is always coloured next. A tidy-up pass then tries to give
countries facing each other across narrow water different colours too, and evens out how
often each colour is used. Exclaves (Kaliningrad, Nakhchivan, French Guiana…) mean the
four-colour theorem doesn't strictly guarantee four colours will work for real countries,
but the real map colours with four without difficulty.

**Updates.** `MapDataStore` keeps downloaded releases in Application Support, only accepts
releases with the same major version (so a format change can't break the app), checks that
the files parse before switching to them, and falls back to the bundled copy otherwise.

**Capitals.** `MapData/places.json` lists each country's capital(s) with the English
Wikipedia article for the country and the city. Capitals come from Natural Earth's populated
places, matched to countries by which outline each one lies in and checked by hand (regional
capitals such as Edinburgh and former ones such as Yangon removed; disputed cases worded
neutrally); capitals of small territories that Natural Earth lacks come from Wikidata. Article
titles come from Wikidata, so "Georgia" means the country, not the US state.

**Wikipedia summaries.** `WikipediaStore` fetches the article summary from Wikipedia's REST API
the first time it's needed and keeps it in Application Support, so it's there offline afterwards.
With "Save for offline use" on (Settings), the app also saves all of them in the background the
first time it's online (well under 1 MB) and refreshes them every few months. Pictures are saved
when first shown.

## Data

Boundaries: [Natural Earth](https://www.naturalearthdata.com) (public domain), packaged as
TopoJSON by [world-atlas](https://github.com/topojson/world-atlas) (ISC licence).
Disputed areas are drawn as Natural Earth shows them. Territory capitals and article titles:
[Wikidata](https://www.wikidata.org) (CC0). Summaries: [Wikipedia](https://en.wikipedia.org)
(CC BY-SA 4.0), credited in the app.
