with Ada.Strings.Fixed;

with I18N.Normalization;

with Guikit.Unicode_Folding;

package body Archive.Folding is

   --  NFC where the i18n data is installed (share/i18n, found by
   --  Archive.Localization.Locate_Locale_Data); without it the text is
   --  folded as it is.
   function Compose (Text : String) return String is
     (if I18N.Normalization.Available then I18N.Normalization.Normalize (Text, I18N.Normalization.NFC) else Text);

   package Unicode is new Guikit.Unicode_Folding (Compose);

   function Fold_Case (Text : String) return String renames Unicode.Fold_Case;

   function Contains_Folded (Haystack : String; Folded_Needle : String) return Boolean is
     (Folded_Needle = "" or else Ada.Strings.Fixed.Index (Fold_Case (Haystack), Folded_Needle) > 0);

end Archive.Folding;
