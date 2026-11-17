require 'test_helper'
require 'minitest/mock'

class SubmissionMetadataCacheTest < ActiveSupport::TestCase
  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @schema = [{'attribute' => 'URI', 'category' => 'general', 'enforce' => ['uri']}]
  end

  teardown do
    Rails.cache = @original_cache
  end

  def reader
    Object.new.extend(MetadataHelper)
  end

  test 'unauthorized response is not cached and a later request recovers' do
    LinkedData::Client::HTTP.stub(:get, '{"status":401,"error":"Unauthorized"}') do
      assert_raises(TypeError) { reader.submission_metadata }
    end
    assert_nil Rails.cache.read('submission_metadata')
    LinkedData::Client::HTTP.stub(:get, @schema.to_json) do
      assert_equal @schema, reader.submission_metadata
    end
  end

  test 'old poisoned cache entries are replaced with a valid schema' do
    Rails.cache.write('submission_metadata', {'status' => 401})
    LinkedData::Client::HTTP.stub(:get, @schema.to_json) do
      assert_equal @schema, reader.submission_metadata
    end
    assert_equal @schema, Rails.cache.read('submission_metadata')
  end

  test 'malformed and incomplete schemas are rejected' do
    ['invalid JSON', '[]', '[null]', '[{"attribute":"URI"}]'].each do |body|
      LinkedData::Client::HTTP.stub(:get, body) do
        assert_raises(JSON::ParserError, TypeError) { reader.submission_metadata }
      end
      assert_nil Rails.cache.read('submission_metadata')
    end
  end

  test 'valid cached metadata does not depend on upstream availability' do
    Rails.cache.write('submission_metadata', @schema)
    LinkedData::Client::HTTP.stub(:get, ->(*) { flunk 'Valid schema was refetched' }) do
      assert_equal @schema, reader.submission_metadata
    end
  end
end
