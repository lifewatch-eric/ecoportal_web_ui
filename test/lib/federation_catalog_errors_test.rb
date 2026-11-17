require 'test_helper'
require 'minitest/mock'

class FederationCatalogErrorsTest < ActiveSupport::TestCase
  TYPE = 'http://data.bioontology.org/metadata/Ontology'.freeze

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  teardown do
    Rails.cache = @original_cache
  end

  test 'root catalog 5xx keeps local results without resolving the failed catalog twice' do
    [500, 502, 503, 504].each do |status|
      Rails.cache.clear
      peer = "http://catalog.fixture.test/status-#{status}"
      request = stub_request(:get, peer).to_return(status: status, body: 'private upstream diagnostics')
      with_reader(peer) do |reader|
        results = reader.all(federate: [:partner])
        assert_equal ['LOCAL'], results.reject(&:errors).map(&:acronym)
        error = results.find(&:errors)
        assert error
        refute_includes error.errors, 'private upstream diagnostics'
        assert_requested request, times: 1
      end
    end
  end

  test 'failed catalog lookups do not poison a later successful lookup' do
    url = 'http://catalog.fixture.test/recovery'
    request = stub_request(:get, url).to_return({status: 503, body: 'unavailable'},
                                              {status: 200, body: catalog(url).to_json})
    stub_request(:get, /\A#{Regexp.escape(url + '/ontologies')}(?:\?.*)?\z/)
      .to_return(body: ontology(url, 'REMOTE').to_json)
    with_reader(url) do |reader|
      assert reader.all(federate: [:partner]).any?(&:errors)
      Rails.cache.delete('federation_portal_up_partner') # The existing retry cooldown has expired.
      2.times do
        assert_equal %w[LOCAL REMOTE], reader.all(federate: [:partner]).map(&:acronym).sort
      end
      assert_requested request, times: 2
    end
  end

  test 'data endpoint failures still retain local results' do
    url = 'http://catalog.fixture.test/data-down'
    root = stub_request(:get, url).to_return(body: catalog(url).to_json)
    data = stub_request(:get, /\A#{Regexp.escape(url + '/ontologies')}(?:\?.*)?\z/)
      .to_return(status: 503, body: 'private upstream diagnostics')
    with_reader(url) do |reader|
      results = reader.all(federate: [:partner])
      assert_equal ['LOCAL'], results.reject(&:errors).map(&:acronym)
      assert results.any?(&:errors)
      assert_requested root, times: 1
      assert_requested data, times: 1
    end
  end

  test 'process interrupts and ordinary errors retain their original identity' do
    client = Class.new do
      def federated_get(_params = {})
        yield 'http://catalog.fixture.test/'
      end
      prepend FederationCatalogErrors
    end.new
    [Interrupt.new, SystemExit.new, RuntimeError.new('ordinary failure')].each do |failure|
      raised = assert_raises(failure.class) { client.federated_get { raise failure } }
      assert_same failure, raised
    end
  end

  private

  def catalog(url)
    {links: {ontologies: url + '/ontologies', '@context' => {ontologies: TYPE}}}
  end

  def ontology(url, acronym)
    [{'@id' => url + '/ontologies/' + acronym, '@type' => TYPE, acronym: acronym, name: acronym}]
  end

  def with_reader(peer)
    local = 'http://local-catalog.fixture.test'
    stub_request(:get, local).to_return(body: catalog(local).to_json)
    stub_request(:get, /\A#{Regexp.escape(local + '/ontologies')}(?:\?.*)?\z/)
      .to_return(body: ontology(local, 'LOCAL').to_json)
    store = ActiveSupport::Cache::MemoryStore.new
    local_connection = LinkedData::Client.send(:faraday_connection, local, 'synthetic-local', store)
    peer_connection = LinkedData::Client.send(:faraday_connection, peer, 'synthetic-partner', store)
    reader = Class.new(LinkedData::Client::Models::Ontology)
    reader.instance_variable_set(:@media_type, TYPE)
    LinkedData::Client::HTTP.stub(:conn, local_connection) do
      LinkedData::Client::HTTP.stub(:federated_conn, {partner: peer_connection}) { yield reader }
    end
  end
end
