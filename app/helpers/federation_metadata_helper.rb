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
    rescue StandardError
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
end
