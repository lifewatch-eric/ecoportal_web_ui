require 'test_helper'
require 'logger'
require 'benchmark'
require 'minitest/autorun'
require 'webmock/minitest'
require 'ontologies_api_client'
require_relative '../../lib/federation_metadata_cache'

class FederationMetadataCacheTest < Minitest::Test
  class LegacyCache < Faraday::ObjectCache
    def call(env)
      Faraday::ObjectCache.instance_method(:call).super_method.bind(self).call(env)
    end
  end

  def setup
    @previous_sync, $FEDERATION_METADATA_SYNC = $FEDERATION_METADATA_SYNC, true
    @previous_cache = LinkedData::Client.settings.cache
    LinkedData::Client.settings.cache = true
    store = ActiveSupport::Cache::MemoryStore.new
    @connection = LinkedData::Client.send(:faraday_connection, 'http://metadata.fixture.test', 'fixture-only', store)
    @legacy = LinkedData::Client.send(:faraday_connection, 'http://metadata.fixture.test', 'fixture-only', store)
    @legacy.builder.swap(Faraday::ObjectCache, LegacyCache)
  end

  def teardown
    $FEDERATION_METADATA_SYNC = @previous_sync
    LinkedData::Client.settings.cache = @previous_cache
  end

  def get(path, connection = @connection)
    LinkedData::Client::HTTP.get(path, {}, connection: connection)
  end

  def test_warm_metadata_client_entries_are_replaced_after_success_and_rollback
    ['/ontologies', '/submissions', '/ontologies/FED', '/ontologies/FED/submissions',
      '/ontologies/FED/submissions/3', '/ontologies/FED/latest_submission',
      '/ontologies/FED/submissions/3/datacite_metadata_json',
      '/ontologies/FED/latest_submission/ecoportal_metadata_json', '/contacts/1', '/agents/1', '/Agents/1'].each do |path|
      uri = 'http://metadata.fixture.test' + path
      stub = stub_request(:get, uri).to_return(
        {body: JSON.generate(description: 'Old metadata'), headers: {'Cache-Control' => 'public, max-age=3600', 'Last-Modified' => 'Tue, 17 Nov 2026 10:00:00 GMT'}},
        {body: JSON.generate(description: 'Success', metadataSyncedAt: '2026-11-17T10:00:00.500Z'), headers: {'Cache-Control' => 'no-store'}},
        {body: JSON.generate(description: 'Rejected candidate'), headers: {'Cache-Control' => 'no-store'}},
        {body: JSON.generate(description: 'Success', metadataSyncedAt: '2026-11-17T10:00:00.500Z'), headers: {'Cache-Control' => 'no-store'}})
      assert_equal 'Old metadata', get(path, @legacy).description
      assert_equal 'Old metadata', get(path, @legacy).description
      assert_requested stub, times: 1

      success = get(path)
      assert_equal 'Success', success.description
      assert_equal '2026-11-17T10:00:00.500Z', success.metadataSyncedAt
      assert_equal 'Rejected candidate', get(path).description
      restored = get(path)
      assert_equal 'Success', restored.description
      assert_equal success.metadataSyncedAt, restored.metadataSyncedAt
      assert_requested stub, times: 4
    end
  end

  def test_metadata_keeps_the_client_cache_when_the_sync_is_off
    $FEDERATION_METADATA_SYNC = false
    path = '/ontologies/OFF/submissions/1' # A path no other test requests: WebMock counts across tests here.
    stub = stub_request(:get, 'http://metadata.fixture.test' + path).to_return(
      {body: JSON.generate(description: 'Cached metadata'), headers: {'Cache-Control' => 'public, max-age=3600', 'Last-Modified' => 'Tue, 17 Nov 2026 10:00:00 GMT'}},
      {body: JSON.generate(description: 'Changed metadata')})
    assert_equal 'Cached metadata', get(path).description
    assert_equal 'Cached metadata', get(path).description
    assert_requested stub, times: 1
  end

  def test_class_responses_keep_the_existing_client_cache
    path = '/ontologies/FED/classes'
    stub = stub_request(:get, 'http://metadata.fixture.test' + path).to_return(
      {body: JSON.generate(description: 'Cached class'), headers: {'Cache-Control' => 'public, max-age=3600', 'Last-Modified' => 'Tue, 17 Nov 2026 10:00:00 GMT'}},
      {body: JSON.generate(description: 'Changed class')})
    assert_equal 'Cached class', get(path).description
    assert_equal 'Cached class', get(path).description
    assert_requested stub, times: 1
  end

  def test_writes_do_not_gain_read_cache_headers
    stub = stub_request(:post, 'http://metadata.fixture.test/ontologies/FED/submissions/3')
      .with { |request| !request.headers.key?('Cache-Control') }.to_return(body: '{}')
    assert_equal 200, @connection.post('/ontologies/FED/submissions/3').status
    assert_requested stub, times: 1
  end
end
