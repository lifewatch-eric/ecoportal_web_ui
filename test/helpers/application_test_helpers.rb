require 'rails/test_help'
module ApplicationTestHelpers

  module FixtureAPI
    def fixture_collection(path)
      json = LinkedData::Client::HTTP.get(path, {include: 'all'}, raw: true)
      resources = LinkedData::Client::HTTP.object_from_json(json)
      raise "Invalid fixture collection at #{path}" unless resources.is_a?(Array)

      resources
    end

    def with_fixture_admin
      previous = Thread.current[:session]
      Thread.current[:session] = nil
      admin = LinkedData::Client::Models::User.authenticate('admin', 'password')
      raise 'Fixture API requires its disposable administrator' unless admin&.apikey.present? && admin.role&.include?('ADMINISTRATOR')

      Thread.current[:session] = {user: admin}
      yield admin
    ensure
      Thread.current[:session] = previous
    end
  end

  def self.transform_models_to_ids(object)
    object = object.dup
    object.each_pair do |key, value|
      if value.is_a?(Array) && value.first.is_a?(LinkedData::Client::Base)
        object[key] = value.map(&:id)
      elsif value.is_a?(LinkedData::Client::Base)
        object[key] = value.id
      end
    end
    object
  end

  module Users
    include FixtureAPI
    def sign_in_as(username)
      user = fixtures(:users)[username]
      logged_in_user = LinkedData::Client::Models::User.authenticate(user.username, user.password)
      logged_in_user = create_user(user) if logged_in_user && !logged_in_user.errors
      logged_in_user
    end

    def create_user(user, admin: false)
      with_fixture_admin do |admin_user|
        conn = fixture_user_connection(admin_user)
        delete_fixture_user(conn, user.username)
        values = user.to_h
        values[:role] = ['ADMINISTRATOR'] if admin
        response = conn.post('/users', values.to_json, 'Content-Type' => 'application/json')
        raise "Fixture user creation failed (HTTP #{response.status})" unless response.status == 201

        created = LinkedData::Client::HTTP.object_from_json(response.body)
        created.password = user.password
        created
      end
    end

    def delete_users(users = LinkedData::Client::Models::User.all)
      Array(users).each do |o|
        LinkedData::Client::Models::Ontology.find_by_acronym(o.acronym).first&.delete
      end
    end

    def delete_user(user)
      with_fixture_admin do |admin_user|
        delete_fixture_user(fixture_user_connection(admin_user), user.username)
      end
    end

    def fixture_user_connection(admin)
      Faraday.new(url: LinkedData::Client.settings.rest_url, headers: {
        'Accept' => 'application/json', 'Authorization' => "apikey token=#{admin.apikey}",
        'Cache-Control' => 'no-cache'
      })
    end

    def delete_fixture_user(conn, username)
      response = conn.get("/users/#{username}")
      return if response.status == 404

      raise "Fixture user lookup failed (HTTP #{response.status})" unless response.status == 200

      response = conn.delete("/users/#{username}")
      raise "Fixture user deletion failed (HTTP #{response.status})" unless response.status == 204
    end
  end

  module Ontologies
    include FixtureAPI

    def create_ontology(ontology, submission)
      with_fixture_admin do
        ontology = LinkedData::Client::Models::Ontology.new(values: ApplicationTestHelpers.transform_models_to_ids(ontology).to_h).save
        raise "Fixture ontology creation failed: #{ontology.errors}" if ontology.errors

        submission[:ontology] = ontology.id
        submission.curatedOn = nil # TODO fix the curatedOn not saving
        submission.naturalLanguage = Array(submission.naturalLanguage).map{|x| x.gsub('iso639-1','iso639-3')}
        submission = LinkedData::Client::Models::OntologySubmission.new(values: ApplicationTestHelpers.transform_models_to_ids(submission).to_h).save
        raise "Fixture submission creation failed: #{submission.errors}" if submission.errors

        [ontology, submission]
      end
    end

    def delete_ontologies(ontologies = @ontologies)
      with_fixture_admin do
        Array(ontologies).each do |o|
          next unless o.acronym
          LinkedData::Client::Models::Ontology.find_by_acronym(o.acronym, invalidate_cache: true).first&.delete
        end
      end
    end
  end

  module Categories
    include FixtureAPI

    def create_category(category)
      with_fixture_admin do
        created = LinkedData::Client::Models::Category.new(values: category.to_h).save
        raise "Fixture category creation failed: #{created.errors}" if created.errors

        created
      end
    end

    def create_categories(categories_data = fixtures(:categories))
      @categories = []
      categories_data.to_a.each do |name, category|
        @categories << create_category(category)
      end
      @categories
    end

    def delete_categories(categories = nil)
      with_fixture_admin do
        Array(categories || fixture_collection('/categories')).each { |g| g.delete }
      end
    end
  end

  module Groups
    include FixtureAPI

    def create_group(group)
      with_fixture_admin do
        created = LinkedData::Client::Models::Group.new(values: group.to_h).save
        raise "Fixture group creation failed: #{created.errors}" if created.errors

        created
      end
    end

    def create_groups(groups_data = fixtures(:groups))
      @groups = []
      groups_data.to_a.each do |name, group|
        @groups << create_group(group)
      end
      @groups
    end

    def delete_groups(groups = nil)
      with_fixture_admin do
        Array(groups || fixture_collection('/groups')).each { |g| g.delete }
      end
    end
  end

  module Agents
    include FixtureAPI

    def delete_agents(agents = nil)
      with_fixture_admin do
        Array(agents || fixture_collection('/agents')).each { |g| g.delete }
      end
    end
  end

  module Federation
    AGROPORTAL = {
      name: 'AgroPortal',
      ui: 'https://agroportal.example.test/',
      api: 'https://data.agroportal.example.test/',
      apikey: 'synthetic-federation-fixture',
      color: '#3CB371',
      'light-color': '#F1F6FA'
    }.freeze

    PORTAL_DOWN = {
      name: 'testportal-down',
      ui: 'https://down.example.test/',
      api: 'https://down.example.test/',
      apikey: 'synthetic-federation-fixture',
    }.freeze

    # Fill the catalog with the portals this one federates with. They are read from the
    # catalog metadata of a running API, which the tests must not write to, so answer
    # the lookup itself and drop what a previous test left in the cache.
    def federate_with(*portals)
      catalog = portals.index_by { |portal| portal[:name].downcase.to_sym }

      @original_catalog_reader ||= FederationHelper.instance_method(:fetch_federated_portals_from_catalog)
      FederationHelper.send(:define_method, :fetch_federated_portals_from_catalog) { |**| catalog }
      Rails.cache.delete(FederatedPortal::CACHE_KEY)
      FederatedPortal.delete_all
      catalog.each_key { |name| Rails.cache.delete("federation_portal_up_#{name}") }
      catalog
    end

    def restore_federation
      return unless @original_catalog_reader

      FederationHelper.send(:define_method, :fetch_federated_portals_from_catalog, @original_catalog_reader)
      @original_catalog_reader = nil
      FederatedPortal.delete_all
      Rails.cache.delete(FederatedPortal::CACHE_KEY)
    end
  end
end
