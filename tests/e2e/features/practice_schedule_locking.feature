Feature: Practice Schedule Locking

  As a League Administrator
  I want to lock specific practice assignments
  So that they are preserved when I re-run the automated scheduler

  Background:
    Given I am logged in as an administrator
    And a practice schedule has been generated

  Scenario: Locking a practice slot
    Given the automated schedule has been generated
    And I am on the Practice Scheduling page
    When I mark the practice for "Team A" as a manual choice
    Then the practice for "Team A" should show a staged manual choice
    When I apply the manual choice
    Then the practice schedule should report a successful apply

  Scenario: Re-running scheduler with locked slots
    Given "Team A" has a locked practice assignment
    When I click the "Auto-Generate" button
    Then the assignment for "Team A" should remain unchanged
    And other unlocked assignments should be updated by the engine

  Scenario: Overriding a saved practice asks for confirmation first
    Given the automated schedule has been generated
    And the roster's "Team A" has a saved practice and a second slot is available
    And I am on the Practice Scheduling page
    When I override "Team A" onto the second practice slot and apply
    Then a dialog asks to replace the saved practice of "Team A"
    And no practice schedule has been saved
    When I accept the override for "Team A" with the reason "Field change"
    Then the save unlocks only the saved practice of "Team A", with reason "field-change"
