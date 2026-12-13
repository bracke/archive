with Ada.Calendar;
with Guikit.Display_Text;

--  The words and numbers archive shows for a size and a time, in the user's
--  locale, the way files shows them -- guikit's (Guikit.Display_Text), over
--  archive's catalogs through Archive.Localization: sizes in decimal units in
--  CLDR's names through humanize ("4.5 MB", "4,5 MB", "٤٫٥ ميغابايت"); a
--  modified time as today or yesterday and the clock time, the weekday within
--  a week and the date beyond it, with the full date and time in CLDR's
--  medium form for a tooltip. Without humanize's catalog or the CLDR data the
--  catalog's own words and plain digits are used. What is archive's own is
--  reading a member's stored time (Epoch_Time). Main-thread only, like
--  Archive.Localization.
package Archive.Display_Text is

   --  @param Value A number.
   --  @param Locale A locale, or "" for the number locale.
   --  @return It with the locale's digits and grouping ("12,345", "12.345").
   function Grouped_Integer_Text (Value : Long_Long_Integer; Locale : String := "") return String
     renames Guikit.Display_Text.Grouped_Integer_Text;

   --  @param Value A byte count.
   --  @param Locale A locale, or "" for the number locale.
   --  @return It as a size ("1.2 MB", "1,2 MB").
   function Size_Text (Value : Long_Long_Integer; Locale : String := "") return String
     renames Guikit.Display_Text.Size_Text;

   --  @param Value The time.
   --  @param Locale A locale, or "" for the date locale.
   --  @return Its full date and time in CLDR's medium form, at the local
   --    offset in force on that date; "" for a time the calendar cannot split.
   function Full_Time_Text (Value : Ada.Calendar.Time; Locale : String := "") return String
     renames Guikit.Display_Text.Full_Time_Text;

   --  A time as a listing shows it: now within a minute, today or yesterday
   --  and the clock time, the weekday within a week, the date beyond it.
   --
   --  @param Value The time to show.
   --  @param Now The present.
   --  @param Locale A locale, or "" for the date locale.
   --  @return Its text; "" for a time the calendar cannot split.
   function Humanized_Time_Text
     (Value  : Ada.Calendar.Time;
      Now    : Ada.Calendar.Time;
      Locale : String := "")
      return String renames Guikit.Display_Text.Humanized_Time_Text;

   --  An archive member's modification time, as its reader stores it:
   --  decimal seconds since 1970-01-01 UTC (tar, cpio, ar).
   --
   --  @param Seconds The stored text.
   --  @param Value Out: the time it names.
   --  @return False when the text is empty, not a number, or out of the
   --    calendar's range; Value is then meaningless.
   function Epoch_Time (Seconds : String; Value : out Ada.Calendar.Time) return Boolean;

end Archive.Display_Text;
