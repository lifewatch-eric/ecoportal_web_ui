ENV['RAILS_ENV'] ||= 'test'
require_relative '../../config/environment'
require 'minitest/autorun'
require 'minitest/mock'
require 'ostruct'

class FederationMetadataSyncControllerTest < Minitest::Test
  class Controller < SubmissionsController
    attr_accessor :test_params, :test_session, :test_status
    attr_reader :redirected_to, :head_status, :rendered
    def params; test_params; end
    def session; test_session; end
    def flash; @test_flash ||= {}; end
    def head(value); @head_status = value; end
    def redirect_to(value); @redirected_to = value; end
    def render(*args, **options); @rendered = [args, options]; end
    def federation_metadata_status(**); test_status; end
    def edit_ontology_submission_path(acronym, id, **options)
      "/ontologies/#{acronym}/submissions/#{id}/edit?invalidate_cache=#{options[:invalidate_cache]}"
    end
  end

  def setup
    @previous_sync, $FEDERATION_METADATA_SYNC = $FEDERATION_METADATA_SYNC, true
    @owner = Object.new
    owner = @owner
    @ontology = OpenStruct.new(acronym: 'FED')
    @ontology.define_singleton_method(:admin?) { |user| user == owner }
    @controller = Controller.new
    @controller.set_request!(ActionDispatch::TestRequest.create)
    @controller.test_params = {ontology_id: 'FED', id: 3, remote_url: 'https://untrusted.example.org'}
    @controller.test_session = {user: @owner}
    @controller.test_status = {'correspondence_confirmed' => true}
  end

  def teardown
    $FEDERATION_METADATA_SYNC = @previous_sync
  end

  def test_sync_off_does_not_reach_the_api
    $FEDERATION_METADATA_SYNC = false
    LinkedData::Client::HTTP.stub(:post, ->(*) { flunk 'Sync posted while the UI sync is off' }) { run_action }
    assert_equal :not_found, @controller.head_status
  end

  def test_api_sync_off_shows_its_own_message
    expected = I18n.t('federation_metadata.sync_disabled')
    # The API's error helper sends {errors: [...], status:}; sync results put error_code at the top.
    ['{"errors":[{"error_code":"sync_disabled"}],"status":409}', '{"error_code":"sync_disabled"}'].each do |body|
      LinkedData::Client::HTTP.stub(:post, body) { run_action }
      assert_equal expected, @controller.flash[:alert]
      @controller.flash.clear
      LinkedData::Client::HTTP.stub(:post, ->(*) { raise StandardError, body }) { run_action }
      assert_equal expected, @controller.flash[:alert]
      @controller.flash.clear
    end
  end

  def render_edit_box(status_body, user: nil)
    view = ApplicationController.new.tap { |c| c.request = ActionDispatch::TestRequest.create }.view_context
    view.instance_variable_set(:@ontology, @ontology)
    view.define_singleton_method(:session) { {user: user} }
    LinkedData::Client::HTTP.stub(:get, status_body) do
      view.render(partial: 'submissions/federation_metadata', locals: {submission: OpenStruct.new(id: 'http://local.example.org/submissions/3', submissionId: 3)})
    end
  end

  def test_edit_box_with_an_unreadable_status_shows_only_the_warning
    html = render_edit_box(->(*) { raise 'private status failure' })
    assert_includes html, I18n.t('federation_metadata.status_unavailable')
    refute_includes html, I18n.t('federation_metadata.managed')
    refute_includes html, I18n.t('federation_metadata.never_synced')
    refute_includes html, 'private status failure'
    readable = render_edit_box(JSON.generate(state: 'ready', managed_fields: ['description']))
    assert_includes readable, I18n.t('federation_metadata.managed')
    refute_includes readable, I18n.t('federation_metadata.status_unavailable')
  end

  def test_admin_sync_button_opens_the_portal_modal
    html = render_edit_box(JSON.generate(state: 'ready', managed_fields: ['description'], latest_submission_id: 3), user: @owner)
    assert_includes html, '/ontologies/FED/submissions/3/metadata_sync/review'
    assert_includes html, 'show-modal'
    refute_includes html, 'data-confirm'
    locked = render_edit_box(JSON.generate(state: 'ready', managed_fields: ['description'], latest_submission_id: 3, error_code: 'sync_in_progress'), user: @owner)
    refute_includes locked, 'metadata_sync/review'
    assert_match(/<button[^>]*disabled/, locked)
  end

  def run_action
    LinkedData::Client::Models::Ontology.stub(:find_by_acronym, [@ontology]) { @controller.metadata_sync }
  end

  def run_review
    LinkedData::Client::Models::Ontology.stub(:find_by_acronym, [@ontology]) { @controller.metadata_sync_review }
  end

  def test_review_popup_is_guarded_and_never_syncs
    @controller.test_status = {'correspondence_confirmed' => true, 'source' => {'portal' => 'Canonical'}}
    LinkedData::Client::HTTP.stub(:post, ->(*) { flunk 'Confirmed review posted to the API' }) { run_review }
    assert_equal [['submissions/metadata_sync_review'], {layout: false}], @controller.rendered
    @controller.test_session = {user: Object.new}
    LinkedData::Client::HTTP.stub(:post, ->(*) { flunk 'Unauthorized review reached API' }) { run_review }
    assert_equal :forbidden, @controller.head_status
    @controller.test_session = {user: @owner}
    $FEDERATION_METADATA_SYNC = false
    LinkedData::Client::HTTP.stub(:post, ->(*) { flunk 'Review posted while the UI sync is off' }) { run_review }
    assert_equal :not_found, @controller.head_status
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

  def test_first_sync_renders_review_without_posting_approval
    @controller.test_status = {'correspondence_confirmed' => false, 'source' => {'portal' => 'Canonical'}}
    LinkedData::Client::HTTP.stub(:post, ->(url, body, **_) {
      assert_match(%r{/metadata_sync/preview\z}, url)
      assert_equal({}, body)
      '{"state":"review","error_code":null,"review_token":"review-fixture","local":{"submission_id":3},"source":{"submission_id":3}}'
    }) { run_review }
    assert @controller.rendered
    assert_equal 'review-fixture', @controller.instance_variable_get(:@federation_review)['review_token']
    assert_nil @controller.redirected_to
    assert_nil @controller.flash[:notice]
  end

  def test_first_sync_without_review_token_does_not_preview
    @controller.test_status = {'correspondence_confirmed' => false, 'source' => {'portal' => 'Canonical'}}
    LinkedData::Client::HTTP.stub(:post, ->(url, body, **_) {
      refute_match(%r{/preview\z}, url)
      '{"state":"warning","error_code":"submission_correspondence_required"}'
    }) { run_action }
    assert_equal I18n.t('federation_metadata.correspondence_required', id: 3), @controller.flash[:alert]
  end

  def test_review_popup_route_and_confirmed_popup_posts_without_token
    assert_equal({controller: 'submissions', action: 'metadata_sync_review', ontology_id: 'FED', id: '3'},
      Rails.application.routes.recognize_path('/ontologies/FED/submissions/3/metadata_sync/review'))
    @controller.instance_variable_set(:@ontology, @ontology)
    @controller.instance_variable_set(:@federation_status, {'correspondence_confirmed' => true,
      'source' => {'portal' => 'Canonical', 'submission_id' => 7, 'ui_url' => 'https://canonical.example.org/ontologies/A'}})
    html = @controller.view_context.render(template: 'submissions/metadata_sync_review')
    assert_includes html, 'application_modal_content'
    assert_includes html, I18n.t('federation_metadata.review_question', acronym: 'FED', id: 7, portal: 'Canonical')
    assert_includes html, 'action="/ontologies/FED/submissions/3/metadata_sync"'
    assert_includes html, 'https://canonical.example.org/ontologies/A'
    refute_includes html, 'review_token'
  end

  def test_review_popup_shows_safe_errors_inside_the_modal
    @controller.test_status = {'correspondence_confirmed' => false, 'source' => {'portal' => 'Canonical'}}
    LinkedData::Client::HTTP.stub(:post, ->(*) { raise StandardError, '{"error_code":"source_unavailable","details":"private"}' }) { run_review }
    assert_equal 'source_unavailable', @controller.instance_variable_get(:@federation_error)
    @controller.instance_variable_set(:@ontology, @ontology)
    html = @controller.view_context.render(template: 'submissions/metadata_sync_review')
    assert_includes html, 'application_modal_content'
    assert_includes html, I18n.t('federation_metadata.source_unavailable')
    refute_includes html, 'private'
    refute_includes html, '<form'
  end

  def test_confirmation_forwards_only_review_token
    @controller.test_params[:review_token] = 'review-fixture'
    LinkedData::Client::HTTP.stub(:post, ->(url, body, **_) {
      refute_match(%r{/preview\z}, url)
      assert_equal({review_token: 'review-fixture'}, body)
      '{"state":"synced","error_code":null}'
    }) { run_action }
    assert @controller.flash[:notice]
  end

  def test_expired_confirmation_and_source_outage_have_distinct_safe_messages
    @controller.test_params[:review_token] = 'expired-fixture'
    LinkedData::Client::HTTP.stub(:post, '{"state":"warning","error_code":"review_expired"}') { run_action }
    assert_equal I18n.t('federation_metadata.review_expired'), @controller.flash[:alert]
    @controller.test_params.delete(:review_token)
    @controller.test_status = {'correspondence_confirmed' => false, 'source' => {'portal' => 'Canonical'}}
    LinkedData::Client::HTTP.stub(:post, ->(*) { raise StandardError, '{"error_code":"source_unavailable","details":"private diagnostic"}' }) { run_action }
    assert_equal I18n.t('federation_metadata.source_unavailable'), @controller.flash[:alert]
    refute_match(/private diagnostic/, @controller.flash[:alert])
  end

  def test_review_page_has_safe_source_link_and_only_nonce_in_confirmation_form
    @controller.instance_variable_set(:@ontology, @ontology)
    @controller.instance_variable_set(:@federation_review, {
      'review_token' => 'review-fixture', 'local' => {'acronym' => 'FED', 'submission_id' => 3},
      'source' => {'portal' => 'Canonical', 'submission_id' => 3, 'acronym' => 'A',
        'version' => '<script>unsafe</script>', 'submission_url' => 'https://canonical.example.org/ontologies/A/submissions/3'}
    })
    html = @controller.view_context.render(template: 'submissions/metadata_sync_review')
    assert_includes html, 'application_modal_content'
    assert_includes html, 'turbo-modal#hide'
    assert_includes html, 'Confirm and synchronize'
    assert_includes html, 'You are about to re-sync the metadata of FED submission 3 with Canonical. Proceed?'
    assert_includes html, 'name="review_token"'
    assert_includes html, 'value="review-fixture"'
    assert_includes html, 'https://canonical.example.org/ontologies/A/submissions/3'
    refute_includes html, '<script>unsafe</script>'
    refute_match(/name="(?:remote_url|metadataSyncApprovedSource|source)"/, html)
  end
end
