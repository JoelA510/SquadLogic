Feature: Weekly field availability imports
  Scenario: A reviewed field import persists across both hosted entry points
    Given I am signed in as the seeded administrator
    When I preview a new practice-only field in the hosted fields import
    Then the practice window is saved only after confirmation
    And the field availability import finds no changes in the same file
