module FederationCatalogErrors
  def federated_get(params = {}, &resolve)
    failed_catalogs = {}
    super(params) do |url|
      next url if failed_catalogs[url]

      begin
        resolve.call(url)
      rescue Exception => error # rubocop:disable Lint/RescueException
        # shortcut: guard the pinned client's repeated resolver; remove after its HTTP error handler is upgraded.
        raise unless error.instance_of?(Exception)

        failed_catalogs[url] = true
        raise
      end
    end
  end
end

LinkedData::Client::RequestFederation::ClassMethods.prepend(FederationCatalogErrors)
