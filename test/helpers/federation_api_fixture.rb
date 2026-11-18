module FederationAPIFixture
  include ApplicationTestHelpers::Federation

  def start_federation_api
    WebMock.disable!
    local = LinkedData::Client.settings.rest_url.chomp('/')
    read = lambda do |path|
      with_fixture_admin do
        body = JSON.parse(LinkedData::Client::HTTP.get(local + path, {include: 'all'}, raw: true))
        raise "Invalid local federation fixture at #{path}" unless body.is_a?(Hash) && body['@id']

        body
      end
    end
    catalog = read.call('/')
    ontology = read.call('/ontologies/STY')
    submission = read.call('/ontologies/STY/submissions/1')
    responses = {}
    @catalog_requests = []
    app = lambda do |env|
      catalog_failure = env['PATH_INFO'].chomp('/') == '/catalog-down'
      @catalog_requests << env['REQUEST_METHOD'] if catalog_failure
      body = responses[env['PATH_INFO']]
      if catalog_failure && env['REQUEST_METHOD'] == 'HEAD'
        [200, {'Content-Type' => 'application/json'}, ['']]
      else
        [body ? 200 : 503, {'Content-Type' => 'application/json'}, [body || '{"error":"Fixture portal unavailable"}']]
      end
    end
    @federation_api_server = Capybara::Server.new(app, host: Capybara.server_host, port: nil).boot
    remote = "http://#{URI(Capybara.app_host).host}:#{@federation_api_server.port}"
    ontology['name'] = 'Federated fixture'
    ontology['hasDomain'] = [local + '/categories/FEDCAT']
    category = {'@id' => local + '/categories/FEDCAT', '@type' => 'http://data.bioontology.org/metadata/Category',
                'acronym' => 'FEDCAT', 'name' => 'Federated category'}
    concept = {'@id' => 'https://example.test/federation#Tissue', '@type' => 'http://www.w3.org/2002/07/owl#Class',
               'prefLabel' => 'Tissue fixture', 'definition' => ['A synthetic federated search result'],
               'links' => {'self' => remote + '/ontologies/FEDFIXTURE/classes/Tissue',
                           'ontology' => local + '/ontologies/STY', 'ui' => AGROPORTAL.fetch(:ui) + 'ontologies/FEDFIXTURE',
                           '@context' => {}}}
    {'/' => catalog, '/ontologies' => [ontology], '/submissions' => [submission],
     '/categories' => [category], '/groups' => [], '/analytics' => {},
     '/search' => {'collection' => [concept]}}.each do |path, body|
      responses[path] = body.to_json.gsub(local, remote).gsub('/STY', '/FEDFIXTURE').gsub('"STY"', '"FEDFIXTURE"')
    end
    responses['/down'] = catalog.to_json.gsub(local, remote + '/down')
    responses['/down/'] = responses['/down']
    responses['/down/categories'] = '[]'
    responses['/down/groups'] = '[]'
    responses['/catalog-down/search'] = responses['/search'].gsub(remote + '/', remote + '/catalog-down/')
    federate_with(AGROPORTAL.merge(api: remote + '/'), PORTAL_DOWN.merge(api: remote + '/down/'),
                  PORTAL_DOWN.merge(name: 'catalog-down', api: remote + '/catalog-down/'))
  end
end
