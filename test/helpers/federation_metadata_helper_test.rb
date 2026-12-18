require 'logger'
require 'minitest/autorun'
require 'minitest/mock'
require 'action_view'
require 'active_support/core_ext/object/blank'
require 'ontologies_api_client'
require 'ostruct'
require_relative '../../app/helpers/federation_metadata_helper'
require_relative '../../app/helpers/submissions_helper'

class FederationMetadataHelperTest < Minitest::Test
  class View < ActionView::Base
    include FederationMetadataHelper
    include SubmissionsHelper
    def params; {id: 3}; end
    def render(*, &block); capture(&block); end
    def t(*); 'Managed at the canonical portal'; end
    def inline_save?; true; end
    def save_button(**); tag.button('Save'); end
    def cancel_button(*); ''.html_safe; end
    def cancel_link(**); '/cancel'; end
    def inline_svg_tag(*, **); '<svg></svg>'.html_safe; end
  end

  def setup
    @previous_sync, $FEDERATION_METADATA_SYNC = $FEDERATION_METADATA_SYNC, true
    @view = View.with_empty_template_cache.new(ActionView::LookupContext.new([]), {}, nil)
    @view.instance_variable_set(:@ontology, OpenStruct.new(acronym: 'FED'))
    @view.instance_variable_set(:@submission, OpenStruct.new(id: 'http://local.example.org/submissions/3', submissionId: 3))
    @previous_rest_url = LinkedData::Client.settings.rest_url
    LinkedData::Client.settings.rest_url = 'https://local-api.example.org'
    @previous_turbo_frame = Object.const_get(:TurboFrameComponent) if Object.const_defined?(:TurboFrameComponent)
    Object.const_set(:TurboFrameComponent, Struct.new(:id, keyword_init: true)) unless @previous_turbo_frame
  end

  def teardown
    $FEDERATION_METADATA_SYNC = @previous_sync
    LinkedData::Client.settings.rest_url = @previous_rest_url
    Object.send(:remove_const, :TurboFrameComponent) unless @previous_turbo_frame
  end

  def status(fields = ['description', 'hasDomain'])
    JSON.generate(state: 'warning', managed_fields: fields, error_code: 'submission_correspondence_required')
  end

  def input(field)
    @view.attribute_form_group_container(field) { @view.tag.input(name: "submission[#{field}]") }
  end

  def test_canonical_input_is_disabled_and_has_no_inline_save
    LinkedData::Client::HTTP.stub(:get, status) do
      html = input('description')
      assert_match(/fieldset disabled=/, html)
      refute_match(/<button/, html)
      assert @view.canonical_metadata_field?('subjects')
    end
  end

  def test_sync_off_reads_no_status_and_locks_nothing
    $FEDERATION_METADATA_SYNC = false
    LinkedData::Client::HTTP.stub(:get, ->(*) { flunk 'Status read while the sync is off' }) do
      refute @view.canonical_metadata_field?('description')
      assert_empty @view.federation_metadata_status['managed_fields']
      assert_match(/<button/, input('description'))
    end
  end

  def test_local_field_keeps_its_editor
    LinkedData::Client::HTTP.stub(:get, status) do
      html = input('pullLocation')
      refute_match(/fieldset/, html)
      assert_match(/<button/, html)
    end
  end

  def test_status_failure_keeps_editor_open_and_hides_raw_error
    LinkedData::Client::HTTP.stub(:get, ->(*) { raise 'private response details' }) do
      refute @view.canonical_metadata_field?('description')
      assert_match(/<button/, input('description'))
      refute_match(/private response/, JSON.generate(@view.federation_metadata_status))
    end
  end

  def test_invalid_source_metadata_has_its_own_message
    key = @view.federation_metadata_error_key('invalid_source_metadata')
    assert_equal 'invalid_source_metadata', key
    %i[en fr].each { |locale| assert I18n.exists?("federation_metadata.#{key}", locale) }
    assert_equal 'failed', @view.federation_metadata_error_key('unknown_code')
  end

  def test_sync_disabled_has_its_own_message
    key = @view.federation_metadata_error_key('sync_disabled')
    assert_equal 'sync_disabled', key
    %i[en fr].each { |locale| assert I18n.exists?("federation_metadata.#{key}", locale) }
  end

  def summary_alert(body, admin: true)
    @view.instance_variable_get(:@ontology).define_singleton_method(:admin?) { |_user| admin }
    @view.define_singleton_method(:session) { {user: 'fixture-user'} }
    @view.define_singleton_method(:render) { |component| component }
    @view.define_singleton_method(:edit_ontology_submission_path) { |acronym, id| "/ontologies/#{acronym}/submissions/#{id}/edit" }
    @view.instance_variable_set(:@federation_metadata_status, nil)
    submission = OpenStruct.new(submissionId: 3)
    LinkedData::Client::HTTP.stub(:get, body) { @view.federation_metadata_summary_alert(submission: submission) }
  end

  def test_summary_alert_shows_admins_a_never_synced_or_failed_submission
    never = summary_alert(JSON.generate(state: 'ready', managed_fields: ['description'], source: {portal: 'Canonical'}))
    assert_instance_of Display::AlertComponent, never
    assert_equal 'info', never.instance_variable_get(:@type)
    first = summary_alert(JSON.generate(state: 'warning', managed_fields: ['description'], error_code: 'submission_correspondence_required'))
    assert_equal 'warning', first.instance_variable_get(:@type)
    failed = summary_alert(JSON.generate(state: 'warning', managed_fields: ['description'], last_synced_at: '2026-12-01', error_code: 'sync_failed'))
    assert_equal 'warning', failed.instance_variable_get(:@type)
  end

  def test_summary_alert_is_silent_for_visitors_synced_unknown_and_unmanaged
    assert_nil summary_alert(->(*) { flunk 'Status read for a visitor' }, admin: false)
    assert_nil summary_alert(JSON.generate(state: 'synced', managed_fields: ['description'], last_synced_at: '2026-12-01'))
    assert_nil summary_alert(JSON.generate(state: 'warning', managed_fields: ['description'], last_synced_at: '2026-12-01', error_code: 'sync_in_progress'))
    assert_nil summary_alert(->(*) { raise 'unreadable' })
    assert_nil summary_alert(JSON.generate(state: 'disabled', managed_fields: []))
    $FEDERATION_METADATA_SYNC = false
    assert_nil summary_alert(->(*) { flunk 'Status read while the sync is off' })
  end

  def test_local_source_and_new_submission_do_not_lock_fields
    LinkedData::Client::HTTP.stub(:get, status([])) do
      refute @view.canonical_metadata_field?('description')
    end
    @view.instance_variable_get(:@submission).id = nil
    refute @view.canonical_metadata_field?('description')
  end

  def test_source_link_refuses_credentials_and_other_schemes
    ['https://canonical.example.org?apikey=secret', 'https://user:secret@canonical.example.org', 'javascript:alert(1)'].each do |url|
      assert_nil @view.federation_source_link('source' => {'ui_url' => url, 'portal' => 'Canonical'})
    end
    assert_match(/https:\/\/canonical.example.org/, @view.federation_source_link('source' => {'ui_url' => 'https://canonical.example.org', 'portal' => 'Canonical'}))
  end

  def test_locked_group_tag_names_the_canonical_portal_without_a_link
    body = JSON.generate(state: 'synced', managed_fields: ['description'],
                         source: {portal: 'Canonical', ui_url: 'https://canonical.example.org/ontologies/FED'})
    LinkedData::Client::HTTP.stub(:get, body) do
      html = input('description')
      assert_match(/federation-locked-tag/, html)
      refute_match(/<a /, html)
    end
  end

  def test_only_the_latest_submission_offers_sync
    assert @view.federation_latest_submission?({'latest_submission_id' => 3}, '3')
    refute @view.federation_latest_submission?({'latest_submission_id' => 4}, 3)
    assert @view.federation_latest_submission?({}, 3)
    assert_equal '8', @view.federation_synced_from_id('synced_from' => 'https://canonical.example.org/ontologies/FED/submissions/8')
    assert_nil @view.federation_synced_from_id({})
    key = @view.federation_metadata_error_key('not_latest_submission')
    %i[en fr].each { |locale| assert I18n.exists?("federation_metadata.#{key}", locale) }
  end

  def test_native_client_base_exception_keeps_fields_open
    # rubocop:disable Lint/RaiseException -- Reproduce native client HTTP 5xx behavior.
    LinkedData::Client::HTTP.stub(:get, ->(*) { raise Exception, 'private API failure' }) do
      refute @view.canonical_metadata_field?('description')
      refute_match(/private API failure/, JSON.generate(@view.federation_metadata_status))
    end
    # rubocop:enable Lint/RaiseException
    @view.instance_variable_set(:@federation_metadata_status, nil)
    LinkedData::Client::HTTP.stub(:get, ->(*) { raise SystemExit }) do
      assert_raises(SystemExit) { @view.federation_metadata_status }
    end
  end
end
