class SubmissionsController < ApplicationController
  include SubmissionsHelper, SubmissionUpdater, OntologyUpdater, FederationMetadataHelper
  layout :determine_layout
  before_action :authorize_and_redirect, :only => [:edit, :update, :create, :new, :metadata_sync, :metadata_sync_review]
  before_action :authorize_read_only, :only => [:new, :create, :edit, :update, :metadata_sync, :metadata_sync_review]
  before_action :submission_metadata, only: [:create, :edit, :new, :update, :index]
  

  def index
    @ontology = LinkedData::Client::Models::Ontology.find_by_acronym(params[:ontology_id]).first

    ontology_not_found(params[:ontology_id]) if @ontology.nil?

    @ont_restricted = ontology_restricted?(@ontology.acronym)

    # Retrieve submissions in descending submissionId order (should be reverse chronological order)
    @submissions = @ontology.explore.submissions({include: "submissionId,creationDate,released,modificationDate,submissionStatus,hasOntologyLanguage,version,diffFilePath,ontology", invalidate_cache: invalidate_cache?})
                            .sort {|a,b| b.submissionId.to_i <=> a.submissionId.to_i } || []

    LOG.add :error, t('submissions.no_submissions_for_ontology', ontology: @ontology.id) if @submissions.empty?
    render :index, layout: nil
  end

  # When getting "Add submission" form to display
  def new
    @ontology = LinkedData::Client::Models::Ontology.find_by_acronym(params[:ontology_id]).first
    @submission = @ontology.explore.latest_submission || LinkedData::Client::Models::OntologySubmission.new
    @submission.id = nil
    @categories = LinkedData::Client::Models::Category.all
    @groups = LinkedData::Client::Models::Group.all
    @user_select_list = LinkedData::Client::Models::User.all.map {|u| [u.username, u.id]}
    @user_select_list.sort! {|a,b| a[1].downcase <=> b[1].downcase}
    @is_update_ontology = true
    render "ontologies/new"
  end

  # Called when form to "Add submission" is submitted
  def create
    @is_update_ontology = true

    if params[:ontology]
      @ontology, response = update_existent_ontology(params[:ontology_id])

      if response.nil? || response_error?(response)
        show_new_errors(response)
        return
      end
    end
    @submission = @ontology.explore.latest_submission({ display: 'all' })
    @submission = save_submission(new_submission_hash(@ontology, @submission))

    if response_error?(@submission)
      show_new_errors(@submission)
    else
      redirect_to "/ontologies/success/#{@ontology.acronym}"
    end
  end

  # Called when form to "Edit submission" is submitted
  def edit_properties
    display_submission_attributes(params[:ontology_id], params[:properties]&.split(','), submissionId: params[:submission_id], inline_save: params[:inline_save]&.eql?('true'))

    attribute_template_output = render_to_string(inline: helpers.render_submission_inputs(params[:container_id] || 'metadata_by_ontology', @submission))

    render inline: attribute_template_output

  end

  def edit
    @ontology = LinkedData::Client::Models::Ontology.find_by_acronym(params[:ontology_id]).first
    ontology_not_found(params[:ontology_id]) unless @ontology
    category_attributes = submission_metadata.group_by{|x| x['category']}.transform_values{|x| x.map{|attr| attr['attribute']} }
    category_attributes = category_attributes.reject{|key| ['no'].include?(key.to_s)}
    category_attributes['general'] << %w[acronym name groups administeredBy sampleQueries]
    category_attributes['licensing'] << 'viewingRestriction'
    category_attributes['relations'] << 'viewOf'
    category_attributes["description"] << %w[hasDomain subjects]
    category_attributes["usage"].delete("hasDomain")
    @selected_attributes = Array(params[:properties])
    if @selected_attributes.empty?
      @categories_order = ['general', 'description', 'dates', 'licensing', 'agents', 'links', 'media', 'community', 'usage' ,'relations', 'content','methodology', 'object description properties']
      @category_attributes = category_attributes
    end
    render 'submissions/edit', layout: params[:container_id] ?  nil : 'ontology'
  end

  def metadata_sync
    @ontology = LinkedData::Client::Models::Ontology.find_by_acronym(params[:ontology_id]).first
    return head :forbidden unless @ontology&.admin?(session[:user])
    return head :not_found unless $FEDERATION_METADATA_SYNC
    begin
      url = federation_metadata_url(@ontology.acronym, params[:id])
      body = params[:review_token].present? ? {review_token: params[:review_token]} : {}
      result = JSON.parse(LinkedData::Client::HTTP.post(url, body, raw: true))
      key = result['state'] == 'synced' && federation_error_code(result).nil? ? :notice : :alert
      message = key == :notice ? 'success' : federation_metadata_error_key(federation_error_code(result))
      flash[key] = t("federation_metadata.#{message}", id: params[:id])
    rescue StandardError => error
      failure = JSON.parse(error.message) rescue nil
      code = federation_error_code(failure)
      flash[:alert] = t("federation_metadata.#{federation_metadata_error_key(code)}", id: params[:id])
    end
    redirect_to edit_ontology_submission_path(@ontology.acronym, params[:id], invalidate_cache: true)
  end

  # Sync confirmation popup (#850): loaded into the portal modal; it never syncs, the form inside posts to metadata_sync.
  def metadata_sync_review
    @ontology = LinkedData::Client::Models::Ontology.find_by_acronym(params[:ontology_id]).first
    return head :forbidden unless @ontology&.admin?(session[:user])
    return head :not_found unless $FEDERATION_METADATA_SYNC
    begin
      @federation_status = federation_metadata_status
      if @federation_status['correspondence_confirmed'] == false && @federation_status['source'].present?
        url = "#{federation_metadata_url(@ontology.acronym, params[:id])}/preview"
        result = JSON.parse(LinkedData::Client::HTTP.post(url, {}, raw: true))
        if result['state'] == 'review' && result['error_code'].nil?
          raise ArgumentError unless result['review_token'].present? && result['local'].is_a?(Hash) && result['source'].is_a?(Hash)
          @federation_review = result
        else
          @federation_error = federation_metadata_error_key(federation_error_code(result))
        end
      elsif @federation_status['unknown']
        @federation_error = 'status_unavailable'
      elsif @federation_status['source'].blank?
        @federation_error = federation_metadata_error_key(@federation_status['error_code'])
      end
    rescue StandardError => error
      failure = JSON.parse(error.message) rescue nil
      @federation_error = federation_metadata_error_key(federation_error_code(failure))
    end
    render 'submissions/metadata_sync_review', layout: false
  end

  # When editing a submission (called when submit "Edit submission information" form)
  def update
    @is_update_ontology = true
    acronym = params[:ontology_id] || params[:acronym]
    submission_id = params[:id]
    if params[:ontology]
      @ontology, response = update_existent_ontology(acronym)

      if response.nil? || response_error?(response)
        show_new_errors(response, partial: 'submissions/form_content', id: 'test')
        return
      end
    end
    headers = {
      'Cache-Control' => 'no-cache, no-store, must-revalidate',
      'Pragma' => 'no-cache',
      'Expires' => '0'
    }
    if params[:submission].nil?
      if params[:attribute] && @ontology
        @submission = @ontology.explore.submissions({ display: 'submissionId' }, submission_id)
        return render_submission_attribute(params[:attribute])
      end
      return redirect_to edit_ontology_submission_path(acronym), headers: headers, notice: t('submissions.submission_updated_successfully')
    end

    @submission, response = update_submission(update_submission_hash(acronym), submission_id, @ontology)
    if params[:attribute].nil?
      if response_error?(response)
        show_new_errors(response, partial: 'submissions/form_content', id: 'test')
      else
        redirect_to edit_ontology_submission_path(acronym),headers: headers, notice: t('submissions.submission_updated_successfully')
      end
    else
      @errors = response_errors(response) if response_error?(response)
      @submission = submission_from_params(params[:submission])
      @submission.submissionId = submission_id
      reset_agent_attributes
      render_submission_attribute(params[:attribute])
    end

  end




end
