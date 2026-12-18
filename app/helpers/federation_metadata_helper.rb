require 'json'
require 'uri'

module FederationMetadataHelper
  def federation_metadata_url(acronym, submission_id)
    base = LinkedData::Client.settings.rest_url.to_s.sub(%r{/$}, '')
    "#{base}/ontologies/#{ERB::Util.url_encode(acronym.to_s)}/submissions/#{Integer(submission_id)}/metadata_sync"
  end

  def federation_metadata_status(submission: @submission)
    id = submission&.submissionId || params[:submission_id] || params[:id]
    return {'managed_fields' => []} if !$FEDERATION_METADATA_SYNC || id.to_s.empty? || @ontology.nil?
    @federation_metadata_status ||= {}
    @federation_metadata_status[[@ontology.acronym, id]] ||= begin
      response = LinkedData::Client::HTTP.get(federation_metadata_url(@ontology.acronym, id),
        {invalidate_cache: true}, raw: true)
      value = JSON.parse(response)
      raise ArgumentError unless value.is_a?(Hash) && value['managed_fields'].is_a?(Array)
      value
    rescue Exception => error # rubocop:disable Lint/RescueException -- Native client raises base Exception for HTTP 5xx.
      raise unless error.instance_of?(Exception) || error.is_a?(StandardError)
      {'state' => 'warning', 'unknown' => true, 'managed_fields' => [], 'error_code' => 'sync_unavailable'}
    end
  end

  def canonical_metadata_field?(field)
    return false unless @submission&.id.present?
    status = federation_metadata_status
    # An unreadable status locks nothing (#850): the API still refuses writes to managed fields.
    status['managed_fields'].include?(field.to_s) ||
      (field.to_s == 'uri' && status['managed_fields'].include?('URI')) ||
      (field.to_s == 'subjects' && status['managed_fields'].include?('hasDomain'))
  end

  def federation_source_url(status)
    uri = URI.parse(status.dig('source', 'ui_url').to_s)
    uri.to_s if uri.scheme == 'https' && uri.host && !uri.userinfo && !uri.query && !uri.fragment
  rescue URI::InvalidURIError
    nil
  end

  def federation_source_link(status)
    url = federation_source_url(status)
    link_to(status.dig('source', 'portal'), url, rel: 'noopener') if url
  end

  # The API only syncs the latest submission; an unknown latest (older API) keeps the old behaviour.
  def federation_latest_submission?(status, submission_id)
    status['latest_submission_id'].nil? || status['latest_submission_id'].to_i == submission_id.to_i
  end

  def federation_synced_from_id(status)
    status['synced_from'].to_s[%r{/submissions/(\d+)\z}, 1]
  end

  # Tag shown on each locked field group, naming the canonical portal.
  def federation_locked_tag
    portal = federation_metadata_status.dig('source', 'portal')
    text = portal ? t('federation_metadata.synced_from', portal: portal) : t('federation_metadata.managed')
    tag.span(class: 'federation-locked-tag') do
      safe_join([inline_svg_tag('icons/lock.svg', aria_hidden: true), tag.span(text)])
    end
  end

  def federation_review_source_link(review)
    source = review['source'] || {}
    federation_source_link('source' => source.merge('ui_url' => source['submission_url']))
  end

  def federation_sync_question(status)
    t('federation_metadata.review_question', acronym: @ontology.acronym,
      id: status.dig('source', 'submission_id'), portal: status.dig('source', 'portal'))
  end

  # Summary page (#850): one line for admins when the latest submission was never synced or its last sync failed.
  def federation_metadata_summary_alert(submission: @submission_latest)
    return unless submission && @ontology.admin?(session[:user])
    status = federation_metadata_status(submission: submission)
    return if status['unknown'] || status['managed_fields'].empty?
    failed = status['error_code'].present? && status['error_code'] != 'sync_in_progress'
    return unless failed || status['last_synced_at'].blank?
    type = failed ? 'warning' : 'info'
    message = failed ? t("federation_metadata.#{federation_metadata_error_key(status['error_code'])}", id: submission.submissionId) :
      t('federation_metadata.summary_never_synced', portal: status.dig('source', 'portal'))
    render Display::AlertComponent.new(message: message, type: type, button: Buttons::RegularButtonComponent.new(
      id: 'federation-metadata-sync', value: t('federation_metadata.summary_open'), variant: 'primary', color: type, size: 'slim',
      href: edit_ontology_submission_path(@ontology.acronym, submission.submissionId)))
  end

  # Sync results carry error_code at the top; the API's error helper wraps it as errors[0] (#850).
  def federation_error_code(body)
    return unless body.is_a?(Hash)
    body['error_code'] || Array(body['errors']).find { |error| error.is_a?(Hash) }&.dig('error_code')
  end

  def federation_metadata_error_key(code)
    {'submission_correspondence_required' => 'correspondence_required', 'source_submission_missing' => 'missing_submission',
      'missing_source_credential' => 'configuration_unavailable', 'source_not_canonical' => 'source_not_canonical',
      'sync_in_progress' => 'in_progress', 'review_expired' => 'review_expired', 'source_unavailable' => 'source_unavailable',
      'invalid_source_metadata' => 'invalid_source_metadata', 'not_latest_submission' => 'not_latest',
      'sync_disabled' => 'sync_disabled'}.fetch(code, 'failed')
  end
end
