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

  def federation_source_link(status)
    source = status['source'] || {}
    uri = URI.parse(source['ui_url'].to_s)
    return unless uri.scheme == 'https' && uri.host && !uri.userinfo && !uri.query && !uri.fragment
    link_to(source['portal'], uri.to_s, rel: 'noopener')
  rescue URI::InvalidURIError
    nil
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
      'invalid_source_metadata' => 'invalid_source_metadata'}.fetch(code, 'failed')
  end
end
