# Timetable files for Proxiride

Proxiride is a free trip planner for public transport in Kuala Lumpur and the Klang Valley. This
repository makes the small timetable files the app reads, so that new timetables reach riders
without an update of the app. The app itself is not here.

Every night at about 04:20 in Malaysia a GitHub job (`.github/workflows/timetables.yml`):

1. downloads the open timetables of KTMB, Rapid KL rail, Rapid KL bus and MRT feeder bus from
   data.gov.my;
2. makes the app's files from them (`tool/publish_data.dart`);
3. checks them. If something is wrong, or far less is in them than before, nothing is published and
   the job fails;
4. publishes them on GitHub Pages if something changed:
   https://aguskresna.github.io/proxiride-data/v1/index.json

The app asks for that small file once a day at most. The request says nothing about the rider.

## Run it by hand

Actions, Timetables, Run workflow. Tick "Publish even if far more changed than usual" only after a look
at what the failed run wrote: a real change of the network looks the same as a broken file.

On a computer with Dart: `dart pub get`, then `dart run tool/publish_data.dart`.

## Where the data comes from

- Timetables, stops and routes: Prasarana Malaysia and KTMB, GTFS feeds of
  [data.gov.my](https://developer.data.gov.my/realtime-api/gtfs-static), licensed
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The files here are changed: made
  smaller, and written in the app's own form.
- The course of the KTM and airport tracks: © OpenStreetMap contributors,
  [ODbL 1.0](https://www.openstreetmap.org/copyright). `tracks.txt` and `tool/data/osm_rail.json` are
  available under that licence.
- Times of the airport trains: kliaekspres.com.

Proxiride is an independent app. It is not affiliated with or endorsed by the Government of Malaysia,
data.gov.my, Prasarana, Rapid KL, KTMB or ERL.
