require 'json'
require 'uri'

module FederationMetadataHelper
  def federation_metadata_url(acronym, submission_id)
    base = LinkedData::Client.settings.rest_url.to_s.sub(%r{/$}, '')
    "#{base}/ontologies/#{ERB::Util.url_encode(acronym.to_s)}/submissions/#{Integer(submission_id)}/metadata_sync"
  end

  def federation_metadata_status(submission: @submission)
    id = submission&.submissionId || params[:submission_id] || params[:id]
    return {'managed_fields' => []} if id.to_s.empty? || @ontology.nil?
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
    status['unknown'] || status['managed_fields'].include?(field.to_s) ||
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

  # Tag shown on each locked field group: names the canonical portal and links to it.
  def federation_locked_tag
    status = federation_metadata_status
    portal = status.dig('source', 'portal')
    text = portal ? t('federation_metadata.synced_from', portal: portal) : t('federation_metadata.managed')
    url = federation_source_url(status)
    edit = url ? safe_join([' · ', link_to(t('federation_metadata.edit_there'), url, rel: 'noopener', target: '_blank')]) : ''
    tag.span(class: 'federation-locked-tag') do
      safe_join([inline_svg_tag('icons/lock.svg', aria_hidden: true), tag.span(text), edit])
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

  def federation_metadata_error_key(code)
    {'submission_correspondence_required' => 'correspondence_required', 'source_submission_missing' => 'missing_submission',
      'missing_source_credential' => 'configuration_unavailable', 'source_not_canonical' => 'source_not_canonical',
      'sync_in_progress' => 'in_progress', 'review_expired' => 'review_expired', 'source_unavailable' => 'source_unavailable',
      'invalid_source_metadata' => 'invalid_source_metadata', 'not_latest_submission' => 'not_latest'}.fetch(code, 'failed')
  end
end
