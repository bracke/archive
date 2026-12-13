with Ada.Strings.Unbounded;

with Humanize.Contexts;

--  archive's user-visible text: the message catalogs (share/archive.catalog,
--  then share/locales/archive-<locale>.catalog as each locale is first used),
--  the locales the process speaks in, and humanize's phrases in the same
--  runtime, as files reads its own. A regional catalog wins over its
--  language's, the language's over the default English, and a key no
--  catalog holds is shown as the key. Main-thread only, like the rest of
--  the interface: a task must not call Text.
package Archive.Localization is

   --  A catalog tag from an operating-system locale name: the codeset goes,
   --  a modifier naming a script becomes the script subtag (sr_RS@latin is
   --  sr-Latn-RS), @valencia the variant, and the rest is i18n's canonical
   --  form (de_DE is de-DE, iw is he).
   --
   --  @param Value Locale text such as da_DK.UTF-8.
   --  @return Normalized locale such as da-DK, or en for empty, C, POSIX or a malformed name.
   function Normalize_Locale (Value : String) return String;

   --  The message locale: LC_ALL, LC_MESSAGES or LANG, by POSIX's precedence,
   --  then the host's own setting (Windows, macOS). Worked out once.
   --
   --  @return The normalized locale; en when nothing decides.
   function System_Locale return String;

   --  The date locale: LC_ALL, LC_TIME or LANG, then the desktop's configured
   --  formats, then the host's setting. Worked out once.
   --
   --  @return The normalized locale; en when nothing decides.
   function System_Time_Locale return String;

   --  The number locale: LC_ALL, LC_NUMERIC or LANG, then the desktop's
   --  configured formats, then the host's setting. Worked out once.
   --
   --  @return The normalized locale; en when nothing decides.
   function System_Number_Locale return String;

   --  Forget the remembered locales, so the next call reads the environment
   --  again: for a caller that changed it (a test).
   procedure Reread_Locale_Environment;

   --  Whether the interface reads right to left: System_Locale is Arabic,
   --  Persian, Urdu, Hebrew, Yiddish or another locale i18n calls right to
   --  left. The window is then drawn mirrored.
   --
   --  @return True for a right-to-left interface locale.
   function Layout_Is_Right_To_Left return Boolean;

   --  The localized text for Key.
   --
   --  @param Key Stable localization key.
   --  @param Locale Requested locale identifier, or empty to use System_Locale.
   --  @return Localized text when known, otherwise Key.
   function Text (Key : String; Locale : String := "") return String;

   --  A named value a message pattern fills in: {Name} in the pattern.
   type Argument is record
      Name  : Ada.Strings.Unbounded.Unbounded_String;
      Value : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   type Argument_List is array (Positive range <>) of Argument;

   --  Key's message pattern with Arguments filled in, in Locale's wording.
   --  A locale without the message takes its language's, then the default's.
   --
   --  @param Key Stable localization key of a message pattern.
   --  @param Arguments The values its placeholders name.
   --  @param Locale Requested locale identifier, or empty to use System_Locale.
   --  @return The rendered message, or Key when it cannot be rendered.
   function Text
     (Key       : String;
      Arguments : Argument_List;
      Locale    : String := "")
      return String;

   --  Text (Key, Arguments) for a pattern with one placeholder.
   --
   --  @param Key Stable localization key of a message pattern.
   --  @param Name The placeholder's name: {Name} in the pattern.
   --  @param Value Its value.
   --  @param Locale Requested locale identifier, or empty to use System_Locale.
   --  @return The rendered message, or Key when it cannot be rendered.
   function Text
     (Key    : String;
      Name   : String;
      Value  : String;
      Locale : String := "")
      return String;

   --  "Label: Value" in the locale's punctuation ("Label : Value" in French).
   --
   --  @param Label The label, already localized.
   --  @param Value Its value.
   --  @param Locale Requested locale identifier, or empty to use System_Locale.
   --  @return The pair as the locale writes it.
   function Label_Value
     (Label  : String;
      Value  : String;
      Locale : String := "")
      return String;

   --  A humanize context for Locale (the system locale when empty), over the
   --  same message runtime as Text: humanize's catalog is loaded into it, so
   --  sizes and times read in CLDR's wording for every locale.
   --
   --  @param Locale Locale identifier, or "" for the system locale.
   --  @return A context over archive's message runtime.
   function Humanize_Context (Locale : String := "") return Humanize.Contexts.Context;

   --  Whether humanize's catalog loaded beside archive's own; without it a
   --  caller keeps archive's wording.
   --
   --  @return True when humanize's catalog is loaded.
   function Humanize_Available return Boolean;

   --  Tell i18n where this program's own copy of its data is: share/i18n
   --  found from the executable's real path. i18n otherwise looks beside the
   --  name the program was started by, which is a bare "archive" when started
   --  through PATH and a symlink's folder when started through one. Call once,
   --  before any text is formatted; without the data numbers, sizes and dates
   --  fall back to plain forms.
   procedure Locate_Locale_Data;

end Archive.Localization;
