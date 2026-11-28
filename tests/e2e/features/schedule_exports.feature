Feature: Schedule exports
  As a league admin
  I want a team's schedule as CSV, as XLSX and as a calendar file
  So that I can share it, print it and put it in a calendar app

  Admin focus R7 (docs/changes/2026-10-22-admin-focus.md): every event the
  schedule shows is in the files (the games are the saved schedule's, each at
  its own start and end), and no export carries a contact column. Admins only
  (docs/changes/2026-10-27-admin-only.md): no coach signs in.

  Scenario: An admin downloads a team's schedule from its team page
    Given I am logged into SquadLogic as an "admin"
    And Team A has an upcoming game and a weekly practice
    When I go to "/team/t1"
    And I download "Calendar (.ics)" from the team page
    Then the calendar "Team_A_Schedule.ics" holds the game against "Team B" and 4 practices of "Team A"
    When I download "CSV" from the team page
    Then the CSV "Team_A_Schedule.csv" lists the game against "Team B" and 4 practices
    And the CSV has no contact column
    When I download "Excel (.xlsx)" from the team page
    Then the workbook "Team_A_Schedule.xlsx" holds the CSV's rows

  Scenario: Team downloads preserve imported and undated games without inventing a kickoff
    Given I am logged into SquadLogic as an "admin"
    And Team A has an upcoming game and a weekly practice
    And Team A is short of 2 practices and its game against "Team B" could not be placed
    And Team A has a home game imported with a date and no kickoff
    When I go to "/team/t1"
    And I download "CSV" from the team page
    Then the team CSV "Team_A_Schedule.csv" includes both unplaced games against "Team B"
    When I download "Excel (.xlsx)" from the team page
    Then the workbook "Team_A_Schedule.xlsx" holds the CSV's rows
    When I download "Calendar (.ics)" from the team page
    Then the calendar "Team_A_Schedule.ics" places only the dated unplaced game

  Scenario: An admin downloads the master schedule as XLSX
    Given I am logged into SquadLogic as an "admin"
    When I click to export the team rosters or schedules
    Then the system should generate the CSV file
    When I download "Download Master XLSX" from the generated files
    Then the workbook "master-schedule.xlsx" has the master schedule's columns

  Scenario: The master schedule lists the practices and games that could not be placed as TIME TBD
    Given I am logged into SquadLogic as an "admin"
    And Team A is short of 2 practices and its game against "Team B" could not be placed
    When I click to export the team rosters or schedules
    Then the system should generate the CSV file
    And the page lists 2 practices of "Team A" and the game against "Team B" as not scheduled yet
    When I download "Download Master CSV" from the generated files
    Then the master CSV "master-schedule.csv" has 2 TIME TBD practices of "Team A" and the TIME TBD game with "Team B" at home to "Team A"
    When I download "Download Master XLSX" from the generated files
    Then the workbook "master-schedule.xlsx" holds the CSV's rows
