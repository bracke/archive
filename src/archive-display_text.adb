with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Interfaces.C;

with Humanize.Bytes;
with Humanize.Datetimes;
with Humanize.Status;
with I18N.Date_Time_Format;
with I18N.Number_Format;

with Archive.Localization;

package body Archive.Display_Text is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Humanize.Status.Status_Code;

   function Number_Locale (Locale : String) return String is
     (if Locale = "" then Archive.Localization.System_Number_Locale
      else Archive.Localization.Normalize_Locale (Locale));

   function Time_Locale (Locale : String) return String is
     (if Locale = "" then Archive.Localization.System_Time_Locale
      else Archive.Localization.Normalize_Locale (Locale));

   function Plain (Value : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Value), Ada.Strings.Left));

   function Grouped_Integer_Text (Value : Long_Long_Integer; Locale : String := "") return String is
      Text      : constant String := Plain (Value);
      Formatted : String (1 .. I18N.Number_Format.Max_Formatted_Length);
      Last      : Natural;
      Ok        : Boolean;
      Overflow  : Boolean;
   begin
      I18N.Number_Format.Format_Into (Text, Number_Locale (Locale), "", Formatted, Last, Ok, Overflow);
      if Ok and then not Overflow and then Last >= Formatted'First then
         return Formatted (Formatted'First .. Last);
      end if;
      --  Without the CLDR data: the plain digits, which no locale misreads.
      return Text;
   end Grouped_Integer_Text;

   function Size_Text (Value : Long_Long_Integer; Locale : String := "") return String is
      Tag : constant String := Number_Locale (Locale);
   begin
      if Value >= 0 and then Archive.Localization.Humanize_Available then
         declare
            Result : constant Humanize.Status.Text_Result :=
              Humanize.Bytes.Format
                (Archive.Localization.Humanize_Context (Tag),
                 Humanize.Bytes.Byte_Count (Value),
                 Humanize.Bytes.Decimal_Byte_Options);
         begin
            if Result.Status = Humanize.Status.Ok then
               return To_String (Result.Text);
            end if;
         end;
      end if;
      return Grouped_Integer_Text (Value, Tag) & " " & Archive.Localization.Text ("details.size.unit.bytes", Tag);
   end Size_Text;

   --  A moment's local wall-clock fields, at the offset in force on that
   --  date (a summer date read in winter keeps its summer hour).
   function Civil (Moment : Ada.Calendar.Time) return Humanize.Datetimes.Civil_Date_Time is
      Year       : Ada.Calendar.Year_Number;
      Month      : Ada.Calendar.Month_Number;
      Day        : Ada.Calendar.Day_Number;
      Hour       : Ada.Calendar.Formatting.Hour_Number;
      Minute     : Ada.Calendar.Formatting.Minute_Number;
      Second     : Ada.Calendar.Formatting.Second_Number;
      Sub_Second : Ada.Calendar.Formatting.Second_Duration;
   begin
      Ada.Calendar.Formatting.Split
        (Moment, Year, Month, Day, Hour, Minute, Second, Sub_Second,
         Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset (Moment));
      return
        (Year => Year, Month => Month, Day => Day,
         Hour => Humanize.Datetimes.Hour_Number (Hour),
         Minute => Humanize.Datetimes.Minute_Number (Minute),
         Second => Humanize.Datetimes.Second_Number (Second));
   end Civil;

   --  Value's local wall-clock time in ISO 8601: "2026-11-22T14:05:09", or
   --  the clock alone.
   function Local_Iso_Text (Value : Ada.Calendar.Time; With_Date : Boolean) return String is
      function Two (Number : Natural) return String is
        ([Character'Val (Character'Pos ('0') + Number / 10 mod 10),
          Character'Val (Character'Pos ('0') + Number mod 10)]);
      Fields : constant Humanize.Datetimes.Civil_Date_Time := Civil (Value);
      Clock  : constant String :=
        Two (Natural (Fields.Hour)) & ":" & Two (Natural (Fields.Minute)) & ":" & Two (Natural (Fields.Second));
   begin
      return
        (if With_Date
         then Two (Fields.Year / 100) & Two (Fields.Year mod 100) & "-" & Two (Fields.Month) & "-"
              & Two (Fields.Day) & "T" & Clock
         else Clock);
   end Local_Iso_Text;

   --  Value in CLDR's medium form in Locale ("Nov 22, 2026, 2:05:09 PM",
   --  "22.11.2026, 14:05:09"), or ISO 8601 without the CLDR data.
   function Formatted_Time_Text (Value : Ada.Calendar.Time; With_Date : Boolean; Locale : String) return String is
      Iso      : constant String := Local_Iso_Text (Value, With_Date);
      Target   : String (1 .. I18N.Date_Time_Format.Max_Formatted_Length);
      Last     : Natural;
      Ok       : Boolean;
      Overflow : Boolean;
   begin
      if With_Date then
         --  Already local wall-clock time: given as UTC and written in UTC,
         --  it is not shifted to the locale's default zone.
         I18N.Date_Time_Format.Format_Date_Time_Into (Iso & "Z", Locale, "medium,UTC", Target, Last, Ok, Overflow);
      else
         I18N.Date_Time_Format.Format_Time_Into (Iso, Locale, "medium", Target, Last, Ok, Overflow);
      end if;
      if Ok and then not Overflow and then Last >= Target'First then
         return Target (Target'First .. Last);
      end if;
      return (if With_Date then Iso (Iso'First .. Iso'First + 9) & " " & Iso (Iso'First + 11 .. Iso'Last) else Iso);
   end Formatted_Time_Text;

   function Full_Time_Text (Value : Ada.Calendar.Time; Locale : String := "") return String is
   begin
      return Formatted_Time_Text (Value, With_Date => True, Locale => Time_Locale (Locale));
   exception
      when Ada.Calendar.Time_Error | Constraint_Error =>
         return "";
   end Full_Time_Text;

   --  The catalog's words for a time a minute or more from Now, without
   --  humanize: today or yesterday and the clock, the weekday within a week,
   --  the full date beyond it. Days are counted between local midnights.
   function Catalog_Relative_Text (Value, Now : Ada.Calendar.Time; Locale : String) return String is
      function Day_Number (Moment : Ada.Calendar.Time) return Integer is
         Fields : constant Humanize.Datetimes.Civil_Date_Time := Civil (Moment);
      begin
         --  Days since 1901-01-01 by the civil date, which no 23- or
         --  25-hour day shifts.
         return Integer (Ada.Calendar.Time_Of (Fields.Year, Fields.Month, Fields.Day, 43_200.0)
                         - Ada.Calendar.Time_Of (1901, 1, 1, 43_200.0)) / 86_400;
      end Day_Number;

      Days_Ago : constant Integer := Day_Number (Now) - Day_Number (Value);
      Clock    : constant String := Formatted_Time_Text (Value, With_Date => False, Locale => Locale);
      Weekday  : constant String :=
        (case Ada.Calendar.Formatting.Day_Of_Week (Value) is
            when Ada.Calendar.Formatting.Monday    => "time.weekday.monday",
            when Ada.Calendar.Formatting.Tuesday   => "time.weekday.tuesday",
            when Ada.Calendar.Formatting.Wednesday => "time.weekday.wednesday",
            when Ada.Calendar.Formatting.Thursday  => "time.weekday.thursday",
            when Ada.Calendar.Formatting.Friday    => "time.weekday.friday",
            when Ada.Calendar.Formatting.Saturday  => "time.weekday.saturday",
            when Ada.Calendar.Formatting.Sunday    => "time.weekday.sunday");
   begin
      if Days_Ago = 0 then
         return Archive.Localization.Text ("time.relative.today", Locale) & " " & Clock;
      elsif Days_Ago = 1 then
         return Archive.Localization.Text ("time.relative.yesterday", Locale) & " " & Clock;
      elsif Days_Ago in 2 .. 6 then
         return Archive.Localization.Text (Weekday, Locale) & " " & Clock;
      end if;
      return Formatted_Time_Text (Value, With_Date => True, Locale => Locale);
   end Catalog_Relative_Text;

   function Humanized_Time_Text
     (Value  : Ada.Calendar.Time;
      Now    : Ada.Calendar.Time;
      Locale : String := "")
      return String
   is
      Tag : constant String := Time_Locale (Locale);
   begin
      if Value > Now - 60.0 and then Value < Now + 60.0 then
         return Archive.Localization.Text ("time.relative.now", Tag);
      elsif Archive.Localization.Humanize_Available then
         declare
            Result : constant Humanize.Status.Text_Result :=
              Humanize.Datetimes.Calendar_Clock_Label
                (Archive.Localization.Humanize_Context (Tag), Civil (Value), Civil (Now));
         begin
            if Result.Status = Humanize.Status.Ok then
               return To_String (Result.Text);
            end if;
         end;
      end if;
      return Catalog_Relative_Text (Value, Now, Tag);
   exception
      when Ada.Calendar.Time_Error | Constraint_Error =>
         return Full_Time_Text (Value, Tag);
   end Humanized_Time_Text;

   function Epoch_Time (Seconds : String; Value : out Ada.Calendar.Time) return Boolean is
      Text : constant String := Ada.Strings.Fixed.Trim (Seconds, Ada.Strings.Both);
   begin
      Value := Ada.Calendar.Clock;
      --  Digits, after an optional minus: a time before 1970.
      if Text = "" or else Text'Length > 18
        or else not (for all Index in Text'Range =>
                       Text (Index) in '0' .. '9' or else (Text (Index) = '-' and then Index = Text'First))
      then
         return False;
      end if;
      Value := Ada.Calendar.Conversions.To_Ada_Time_64 (Interfaces.C.long_long'Value (Text));
      return True;
   exception
      when Ada.Calendar.Time_Error | Constraint_Error =>
         return False;
   end Epoch_Time;

end Archive.Display_Text;
