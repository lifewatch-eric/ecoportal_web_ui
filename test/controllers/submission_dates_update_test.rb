ENV['RAILS_ENV'] ||= 'test'
require_relative '../../config/environment'
require 'minitest/autorun'
require 'ostruct'

# The edit form sends dates as a day only, so an untouched date must not overwrite the stored time.
class SubmissionDatesUpdateTest < Minitest::Test
  class Updater
    include SubmissionUpdater
    def submission_metadata
      [{ 'attribute' => 'creationDate', 'enforce' => ['date_time'] },
       { 'attribute' => 'modificationDate', 'enforce' => ['date_time'] },
       { 'attribute' => 'version', 'enforce' => [] }]
    end
  end

  class Submission < OpenStruct
    def update(values:, **)
      self.sent = values.to_h
      nil
    end
  end

  def sent(values, stored)
    submission = Submission.new(stored)
    explore = Object.new
    explore.define_singleton_method(:submissions) { |*| submission }
    Updater.new.update_submission(values, 1, OpenStruct.new(explore: explore))
    submission.sent
  end

  STORED = { creationDate: '2022-02-04T14:07:07-08:00', modificationDate: nil, version: '1' }.freeze

  def test_unchanged_day_is_not_sent
    values = { creationDate: '2022-02-04', modificationDate: '', version: '2' }.with_indifferent_access
    assert_equal({ 'modificationDate' => '', 'version' => '2' }, sent(values, STORED))
  end

  def test_changed_added_and_cleared_dates_are_sent
    values = { creationDate: '2022-02-05', modificationDate: '2023-01-01' }.with_indifferent_access
    assert_equal values, sent(values, STORED)
    assert_equal({ 'creationDate' => '' }, sent({ creationDate: '' }.with_indifferent_access, STORED))
  end

  def test_day_is_the_one_shown_in_the_form_not_utc
    late = STORED.merge(creationDate: '2022-02-04T23:30:00-08:00')
    assert_empty sent({ creationDate: '2022-02-04' }.with_indifferent_access, late)
  end

  def test_bulk_edit_values_stay_complete_for_the_next_ontology
    values = ActionController::Parameters.new(creationDate: '2022-02-04').permit!
    assert_empty sent(values, STORED)
    assert_equal({ 'creationDate' => '2022-02-04' }, sent(values, STORED.merge(creationDate: '2020-01-01T10:00:00Z')))
  end
end
