ENV['RAILS_ENV'] ||= 'test'
require_relative '../../config/environment'
require 'minitest/autorun'
require 'minitest/mock'
require 'ostruct'

class FederationMetadataSyncControllerTest < Minitest::Test
  class Controller < SubmissionsController
    attr_accessor :test_params, :test_session
    attr_reader :redirected_to, :head_status
    def params; test_params; end
    def session; test_session; end
    def flash; @test_flash ||= {}; end
    def head(value); @head_status = value; end
    def redirect_to(value); @redirected_to = value; end
    def edit_ontology_submission_path(acronym, id, **options)
      "/ontologies/#{acronym}/submissions/#{id}/edit?invalidate_cache=#{options[:invalidate_cache]}"
    end
  end

  def setup
    @owner = Object.new
    owner = @owner
    @ontology = OpenStruct.new(acronym: 'FED')
    @ontology.define_singleton_method(:admin?) { |user| user == owner }
    @controller = Controller.new
    @controller.test_params = {ontology_id: 'FED', id: 3, remote_url: 'https://untrusted.example.org'}
    @controller.test_session = {user: @owner}
  end

  def run_action
    LinkedData::Client::Models::Ontology.stub(:find_by_acronym, [@ontology]) { @controller.metadata_sync }
  end

  def test_non_owner_cannot_call_sync
    @controller.test_session = {user: Object.new}
    LinkedData::Client::HTTP.stub(:post, ->(*) { flunk 'Unauthorized action reached API' }) { run_action }
    assert_equal :forbidden, @controller.head_status
  end

  def test_owner_posts_only_to_local_api_and_refreshes_metadata
    LinkedData::Client::HTTP.stub(:post, ->(url, body, **_) {
      assert_match(%r{/ontologies/FED/submissions/3/metadata_sync\z}, url)
      refute_match(/untrusted/, url)
      assert_equal({}, body)
      '{"state":"synced","error_code":null}'
    }) { run_action }
    assert @controller.flash[:notice]
    assert_match(/invalidate_cache=true/, @controller.redirected_to)
  end

  def test_failure_message_does_not_expose_response_details
    LinkedData::Client::HTTP.stub(:post, ->(*) { raise StandardError, 'private remote diagnostics' }) { run_action }
    assert @controller.flash[:alert]
    refute_match(/private remote/, @controller.flash[:alert])
  end
end
