# Local Rails and browser tests

Use a disposable local API, database, RDF store and search indexes. These tests create and delete fixture users, ontologies, categories, groups and agents. Never point them at DEV, PROD or another shared dataset.

The API fixture needs its existing local `admin` / `password` administrator and the bundled STY semantic-types submission. Its RDF, generated labels/mapping triples, term index, `ontology_data` resource index and CSV export must be prepared before Rails boots. The actual bundled file syntax is Turtle. Loading RDF alone is insufficient for the download and content-resolution tests. In the disposable API runtime, run the existing `GenerateMissingLabels` service with a fully loaded ontology and a writable fixture output directory, then `OntologySubmissionIndexer` and `OntologySubmissionAllDataIndexer` to build the indexes and CSV; no external source download is needed.

With local configuration and assets prepared:

```sh
RAILS_ENV=test bundle exec rails db:prepare
RAILS_ENV=test bundle exec rails assets:precompile
bundle exec rails test
CI=1 bundle exec rails test:system
```

`API_URL` and `API_KEY` must refer to that disposable API. Supply keys through local configuration or the environment, never through tracked files or test output. Fixture mutations authenticate as the local fixture administrator and restore the previous thread identity, including on failure.

The browser tests use Selenium at `http://localhost:4444` and serve Rails on port 3001. Configure `UI_URL` for that test server. The browser and API must be able to resolve/reach the test runner's hostname. The ontology upload tests serve the bundled `files/ontology.rdf` from another automatically selected local port; they do not download a W3C file. The federation tests likewise serve a synthetic partner API locally, including an unavailable endpoint. Annotator and recommender result tests use their checked-in response fixtures. No partner API credentials, mgrep process or live recommendation service is required for these browser assertions.

Test-only CSRF configuration and the process-local cache do not affect development or production settings. Integration tests omit authenticity tokens; browser form tests still exercise the real HTTP, controller and view paths. The unrelated landscape controller test remains explicitly skipped by its existing test definition.

Root-catalog outage regressions deliberately return a successful HEAD but a failed catalog GET. Both browse and search must keep local results and show the failed-portal warning, with the actual GET recorded. Unit tests also cover 500/502/503/504, recovery after the existing retry cooldown and preservation of process-control exceptions. The client compatibility adapter is independent of HTTP caching and should be removed when the pinned client's failing-link error handler is upgraded.
