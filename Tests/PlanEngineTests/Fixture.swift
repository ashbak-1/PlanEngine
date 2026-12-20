// PlanEngine: Microsoft Project XML plans in Swift
// Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.

/// A plan written by hand from Microsoft's published Project XML schema
/// (CLEANROOM.md). It is not taken from any other project or tool.
let fixtureXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<!-- Written by hand from Microsoft's published Project XML schema. -->
<Project xmlns="http://schemas.microsoft.com/project">
  <SaveVersion>14</SaveVersion>
  <Name>Fixture.xml</Name>
  <Title>Office move</Title>
  <Company>Example Pty Ltd</Company>
  <ScheduleFromStart>1</ScheduleFromStart>
  <StartDate>2026-03-02T08:00:00</StartDate>
  <FinishDate>2026-03-20T17:00:00</FinishDate>
  <CalendarUID>1</CalendarUID>
  <DefaultStartTime>08:00:00</DefaultStartTime>
  <DefaultFinishTime>17:00:00</DefaultFinishTime>
  <MinutesPerDay>480</MinutesPerDay>
  <MinutesPerWeek>2400</MinutesPerWeek>
  <DaysPerMonth>20</DaysPerMonth>
  <HonorConstraints>1</HonorConstraints>
  <ExtendedAttributes>
    <ExtendedAttribute>
      <FieldID>188743731</FieldID>
      <FieldName>Text1</FieldName>
      <Alias>Cost centre</Alias>
    </ExtendedAttribute>
  </ExtendedAttributes>
  <Calendars>
    <Calendar>
      <UID>1</UID>
      <Name>Standard</Name>
      <IsBaseCalendar>1</IsBaseCalendar>
      <WeekDays>
          <WeekDay><DayType>1</DayType><DayWorking>0</DayWorking></WeekDay>
          <WeekDay><DayType>2</DayType><DayWorking>1</DayWorking><WorkingTimes><WorkingTime><FromTime>08:00:00</FromTime><ToTime>12:00:00</ToTime></WorkingTime><WorkingTime><FromTime>13:00:00</FromTime><ToTime>17:00:00</ToTime></WorkingTime></WorkingTimes></WeekDay>
          <WeekDay><DayType>3</DayType><DayWorking>1</DayWorking><WorkingTimes><WorkingTime><FromTime>08:00:00</FromTime><ToTime>12:00:00</ToTime></WorkingTime><WorkingTime><FromTime>13:00:00</FromTime><ToTime>17:00:00</ToTime></WorkingTime></WorkingTimes></WeekDay>
          <WeekDay><DayType>4</DayType><DayWorking>1</DayWorking><WorkingTimes><WorkingTime><FromTime>08:00:00</FromTime><ToTime>12:00:00</ToTime></WorkingTime><WorkingTime><FromTime>13:00:00</FromTime><ToTime>17:00:00</ToTime></WorkingTime></WorkingTimes></WeekDay>
          <WeekDay><DayType>5</DayType><DayWorking>1</DayWorking><WorkingTimes><WorkingTime><FromTime>08:00:00</FromTime><ToTime>12:00:00</ToTime></WorkingTime><WorkingTime><FromTime>13:00:00</FromTime><ToTime>17:00:00</ToTime></WorkingTime></WorkingTimes></WeekDay>
          <WeekDay><DayType>6</DayType><DayWorking>1</DayWorking><WorkingTimes><WorkingTime><FromTime>08:00:00</FromTime><ToTime>12:00:00</ToTime></WorkingTime><WorkingTime><FromTime>13:00:00</FromTime><ToTime>17:00:00</ToTime></WorkingTime></WorkingTimes></WeekDay>
          <WeekDay><DayType>7</DayType><DayWorking>0</DayWorking></WeekDay>
      </WeekDays>
      <Exceptions>
        <Exception>
          <EnteredByOccurrences>0</EnteredByOccurrences>
          <TimePeriod><FromDate>2026-03-09T00:00:00</FromDate><ToDate>2026-03-09T23:59:00</ToDate></TimePeriod>
          <Occurrences>1</Occurrences>
          <Name>Labour Day</Name>
          <Type>1</Type>
          <Period>1</Period>
          <DayWorking>0</DayWorking>
        </Exception>
        <Exception>
          <EnteredByOccurrences>1</EnteredByOccurrences>
          <TimePeriod><FromDate>2026-12-25T00:00:00</FromDate><ToDate>2030-12-25T23:59:00</ToDate></TimePeriod>
          <Occurrences>5</Occurrences>
          <Name>Christmas</Name>
          <Type>2</Type>
          <Month>11</Month>
          <MonthDay>25</MonthDay>
          <DayWorking>0</DayWorking>
        </Exception>
      </Exceptions>
    </Calendar>
    <Calendar>
      <UID>2</UID>
      <Name>Pat</Name>
      <IsBaseCalendar>0</IsBaseCalendar>
      <BaseCalendarUID>1</BaseCalendarUID>
      <WeekDays>
        <WeekDay><DayType>6</DayType><DayWorking>0</DayWorking></WeekDay>
      </WeekDays>
    </Calendar>
  </Calendars>
  <Tasks>
    <Task><UID>0</UID><ID>0</ID><Name>Office move</Name><OutlineLevel>0</OutlineLevel><Summary>1</Summary></Task>
    <Task>
      <UID>1</UID><ID>1</ID><Name>Planning</Name><Type>1</Type><OutlineNumber>1</OutlineNumber><OutlineLevel>1</OutlineLevel>
      <Start>2026-03-02T08:00:00</Start><Finish>2026-03-06T17:00:00</Finish>
      <Duration>PT40H0M0S</Duration><DurationFormat>7</DurationFormat><Summary>1</Summary>
    </Task>
    <Task>
      <UID>2</UID><ID>2</ID><Name>Survey &amp; measure</Name><Active>1</Active><Type>0</Type><OutlineLevel>2</OutlineLevel>
      <Start>2026-03-02T08:00:00</Start><Finish>2026-03-03T17:00:00</Finish>
      <Duration>PT16H0M0S</Duration><DurationFormat>7</DurationFormat>
      <Cost>1200</Cost>
      <PercentComplete>50</PercentComplete>
      <ActualStart>2026-03-02T08:00:00</ActualStart>
      <ConstraintType>0</ConstraintType>
      <CalendarUID>-1</CalendarUID>
      <Notes>Bring the laser measure.</Notes>
      <ExtendedAttribute><FieldID>188743731</FieldID><Value>CC-42</Value></ExtendedAttribute>
      <Baseline><Number>0</Number><Start>2026-03-02T08:00:00</Start><Finish>2026-03-03T17:00:00</Finish><Duration>PT16H0M0S</Duration><DurationFormat>7</DurationFormat><Work>PT16H0M0S</Work><Cost>120000</Cost></Baseline>
    </Task>
    <Task>
      <UID>3</UID><ID>3</ID><Name>Floor plan</Name><OutlineLevel>2</OutlineLevel>
      <Duration>PT24H0M0S</Duration><DurationFormat>39</DurationFormat>
      <PredecessorLink><PredecessorUID>2</PredecessorUID><Type>1</Type><CrossProject>0</CrossProject><LinkLag>4800</LinkLag><LagFormat>7</LagFormat></PredecessorLink>
    </Task>
    <Task>
      <UID>4</UID><ID>4</ID><Name>Blank</Name><IsNull>1</IsNull><OutlineLevel>1</OutlineLevel>
    </Task>
    <Task>
      <UID>5</UID><ID>5</ID><Name>Sign-off</Name><OutlineLevel>1</OutlineLevel>
      <Duration>PT0H0M0S</Duration><DurationFormat>7</DurationFormat><Milestone>1</Milestone>
      <ConstraintType>4</ConstraintType><ConstraintDate>2026-03-12T08:00:00</ConstraintDate>
      <Deadline>2026-03-13T17:00:00</Deadline>
      <PredecessorLink><PredecessorUID>1</PredecessorUID><Type>1</Type><LinkLag>0</LinkLag><LagFormat>7</LagFormat></PredecessorLink>
      <PredecessorLink><PredecessorUID>99</PredecessorUID><Type>1</Type></PredecessorLink>
    </Task>
    <Task>
      <UID>6</UID><ID>6</ID><Name>Move</Name><OutlineLevel>1</OutlineLevel>
      <Duration>PT16H0M0S</Duration><DurationFormat>7</DurationFormat>
      <PredecessorLink><PredecessorUID>5</PredecessorUID><Type>3</Type><LinkLag>500</LinkLag><LagFormat>19</LagFormat></PredecessorLink>
    </Task>
  </Tasks>
  <Resources>
    <Resource><UID>0</UID><ID>0</ID><IsNull>0</IsNull></Resource>
    <Resource><UID>1</UID><ID>1</ID><Name>Pat</Name><Type>1</Type><Initials>P</Initials><Group>Facilities</Group><EmailAddress>pat@example.com</EmailAddress><MaxUnits>1</MaxUnits><Work>PT16H0M0S</Work><CalendarUID>2</CalendarUID></Resource>
    <Resource><UID>2</UID><ID>2</ID><Name>Boxes</Name><Type>0</Type><MaterialLabel>box</MaterialLabel><MaxUnits>1</MaxUnits></Resource>
    <Resource><UID>3</UID><ID>3</ID><Name>Travel</Name><Type>1</Type><IsCostResource>1</IsCostResource></Resource>
  </Resources>
  <Assignments>
    <Assignment><UID>1</UID><TaskUID>2</TaskUID><ResourceUID>1</ResourceUID><Cost>1200</Cost><Units>0.5</Units><Work>PT8H0M0S</Work></Assignment>
    <Assignment><UID>2</UID><TaskUID>6</TaskUID><ResourceUID>-65535</ResourceUID><Units>1</Units><Work>PT16H0M0S</Work></Assignment>
    <Assignment><UID>3</UID><TaskUID>6</TaskUID><ResourceUID>42</ResourceUID><Units>1</Units></Assignment>
  </Assignments>
</Project>
"""
