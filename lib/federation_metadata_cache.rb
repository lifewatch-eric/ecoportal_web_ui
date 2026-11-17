require 'ontologies_api_client/middleware/faraday-object-cache'

module FederationMetadataCache
  METADATA_PATH = %r{
    \A/(?:
      ontologies(?:/[^/]+(?:/(?:latest_submission|submissions)(?:/\d+)?)?)?
      | submissions
      | (?:contacts|[Aa]gents)(?:/[^/]+)?
    )(?:/(?:datacite_metadata_json|ecoportal_metadata_json))?/?\z
  }x.freeze

  def call(env)
    # Discard entries populated before metadata reads became non-cacheable.
    if %i[get head].include?(env[:method]) && METADATA_PATH.match?(env[:url].path)
      env[:request_headers][:invalidate_cache] = true
    end
    super
  end
end

Faraday::ObjectCache.prepend(FederationMetadataCache)
