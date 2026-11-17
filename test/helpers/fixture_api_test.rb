require 'test_helper'
require 'minitest/mock'
require_relative 'application_test_helpers'

class FixtureAPITest < ActiveSupport::TestCase
  include ApplicationTestHelpers::FixtureAPI

  test 'fixture identity is scoped and restored even when setup fails' do
    previous = Thread.current[:session]
    original = {user: 'previous test identity'}
    Thread.current[:session] = original
    admin = OpenStruct.new(apikey: 'synthetic-token', role: ['ADMINISTRATOR'])
    LinkedData::Client::Models::User.stub(:authenticate, admin) do
      assert_raises(RuntimeError) do
        with_fixture_admin do
          assert_same admin, Thread.current[:session][:user]
          raise 'fixture failure'
        end
      end
    end
    assert_same original, Thread.current[:session]
  ensure
    Thread.current[:session] = previous
  end

  test 'API value conversion preserves the original fixture models' do
    category = LinkedData::Client::Models::Category.new(values: {id: 'https://example.test/categories/FIX'})
    original = OpenStruct.new(hasDomain: [category])
    converted = ApplicationTestHelpers.transform_models_to_ids(original)
    assert_equal [category.id], converted.hasDomain
    assert_same category, original.hasDomain.first
  end

  test 'fixture cleanup fetches a fresh collection and rejects API errors' do
    LinkedData::Client::HTTP.stub(:get, ->(path, _params, options) {
      assert_equal '/groups', path
      assert options[:raw]
      '[]'
    }) do
      assert_empty fixture_collection('/groups')
    end
    LinkedData::Client::HTTP.stub(:get, '{"status":401,"error":"Unauthorized"}') do
      assert_raises(RuntimeError) { fixture_collection('/groups') }
    end
  end
end
