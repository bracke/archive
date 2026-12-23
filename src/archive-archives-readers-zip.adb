with Ada.Directories;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Interfaces;

with Archive.Archives.Paths;
with Archive.Archives.Streams;
with Archive.Compression.Zlib;
with Archive.Resource_Limits;
with Archive.Verification.CRC32;
with CryptoLib.Ciphers;
with CryptoLib.Errors;
with CryptoLib.Macs;

package body Archive.Archives.Readers.Zip is
   use Ada.Strings.Unbounded;
   use type Ada.Directories.File_Size;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Ada.Streams.Stream_Element_Offset;
   use type Archive.Archives.Errors.Error_Code;
   use type Archive.Archives.Entries.Compression_Method;
   use type Archive.Archives.Entries.Encryption_State;
   use type Archive.Types.Uncompressed_Size;
   use type Zlib.Byte;
   use type Zlib.Status_Code;

   EOCD_Min_Size : constant Natural := 22;
   ZIP_Traditional_Header_Length : constant Natural := 12;
   ZIP_AES_Authentication_Length : constant Natural := 10;
   ZIP_AES_Verifier_Length : constant Natural := 2;
   Max_EOCD_Search : constant Natural := EOCD_Min_Size + 65_535;
   Max_Zip_Record_Metadata : constant Natural :=
     Natural
       (Archive.Resource_Limits.Hard_Ceiling
          (Archive.Resource_Limits.Metadata_Bytes_Per_Entry));

   procedure Read_File_Slice
     (Path   : String;
      Offset : Natural;
      Bytes  : out Zlib.Byte_Array;
      Status : out Archive.Archives.Errors.Error_Code)
   is
      File : Ada.Streams.Stream_IO.File_Type;
      Last : Ada.Streams.Stream_Element_Offset := 0;
   begin
      Status := Archive.Archives.Errors.Ok;
      if Bytes'Length = 0 then
         return;
      end if;

      declare
         Raw  : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Bytes'Length));
      begin
         Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path, Form => "shared=no");
         Ada.Streams.Stream_IO.Set_Index
           (File, Ada.Streams.Stream_IO.Count (Offset + 1));
         Ada.Streams.Stream_IO.Read (File, Raw, Last);
         Ada.Streams.Stream_IO.Close (File);

         if Last < Raw'First
           or else Natural (Last - Raw'First + 1) /= Bytes'Length
         then
            Status := Archive.Archives.Errors.Read_Failed;
            return;
         end if;

         for Index in Bytes'Range loop
            Bytes (Index) :=
              Zlib.Byte
                (Raw
                   (Raw'First
                    + Ada.Streams.Stream_Element_Offset (Index - Bytes'First)));
         end loop;
      end;
   exception
      when Storage_Error =>
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         Status := Archive.Archives.Errors.Limit_Exceeded;
      when others =>
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         Status := Archive.Archives.Errors.Read_Failed;
   end Read_File_Slice;

   function In_Range
     (Bytes  : Zlib.Byte_Array;
      Offset : Natural;
      Count  : Natural)
      return Boolean
   is
   begin
      return Count <= Bytes'Length
        and then Offset <= Bytes'Length - Count;
   end In_Range;

   function Within_Metadata_Limit (Count : Natural) return Boolean is
   begin
      return Count <= Max_Zip_Record_Metadata;
   end Within_Metadata_Limit;

   function Octet (Bytes : Zlib.Byte_Array; Offset : Natural) return Zlib.Byte is
   begin
      return Bytes (Bytes'First + Offset);
   end Octet;

   type ZIP_Crypto_State is record
      Key0 : Interfaces.Unsigned_32 := 16#1234_5678#;
      Key1 : Interfaces.Unsigned_32 := 16#2345_6789#;
      Key2 : Interfaces.Unsigned_32 := 16#3456_7890#;
   end record;

   function CRC32_Update
     (Current : Interfaces.Unsigned_32;
      Byte    : Zlib.Byte)
      return Interfaces.Unsigned_32
   is
      C : Interfaces.Unsigned_32 := Current xor Interfaces.Unsigned_32 (Byte);
   begin
      for Bit in 1 .. 8 loop
         if (C and 1) = 1 then
            C := Interfaces.Shift_Right (C, 1) xor 16#EDB8_8320#;
         else
            C := Interfaces.Shift_Right (C, 1);
         end if;
      end loop;
      return C;
   end CRC32_Update;

   procedure Update_Crypto_Key
     (State : in out ZIP_Crypto_State;
      Plain : Zlib.Byte)
   is
   begin
      State.Key0 := CRC32_Update (State.Key0, Plain);
      State.Key1 :=
        (State.Key1 + (State.Key0 and 16#FF#)) * 134_775_813 + 1;
      State.Key2 :=
        CRC32_Update
          (State.Key2,
           Zlib.Byte (Interfaces.Shift_Right (State.Key1, 24) and 16#FF#));
   end Update_Crypto_Key;

   function Initialized_Crypto (Password : String) return ZIP_Crypto_State is
      State : ZIP_Crypto_State;
   begin
      for Ch of Password loop
         Update_Crypto_Key (State, Zlib.Byte (Character'Pos (Ch)));
      end loop;
      return State;
   end Initialized_Crypto;

   function Crypto_Byte (State : ZIP_Crypto_State) return Zlib.Byte is
      Temp : constant Interfaces.Unsigned_32 := State.Key2 or 2;
   begin
      return Zlib.Byte
        (Interfaces.Shift_Right ((Temp * (Temp xor 1)), 8) and 16#FF#);
   end Crypto_Byte;

   procedure Decrypt_In_Place
     (State : in out ZIP_Crypto_State;
      Bytes : in out Zlib.Byte_Array)
   is
   begin
      for Index in Bytes'Range loop
         declare
            Plain : constant Zlib.Byte := Bytes (Index) xor Crypto_Byte (State);
         begin
            Bytes (Index) := Plain;
            Update_Crypto_Key (State, Plain);
         end;
      end loop;
   end Decrypt_In_Place;

   function ZIP_Check_Byte
     (Item : Archive.Archives.Entries.Archive_Entry)
      return Zlib.Byte
   is
   begin
      if Item.CRC32.Present then
         return Zlib.Byte
           (Interfaces.Shift_Right
              (Interfaces.Unsigned_32 (Item.CRC32.Value), 24)
            and 16#FF#);
      end if;
      return 0;
   end ZIP_Check_Byte;

   function U16 (Bytes : Zlib.Byte_Array; Offset : Natural) return Interfaces.Unsigned_16 is
   begin
      return Interfaces.Unsigned_16 (Octet (Bytes, Offset))
        or Interfaces.Shift_Left (Interfaces.Unsigned_16 (Octet (Bytes, Offset + 1)), 8);
   end U16;

   function U32 (Bytes : Zlib.Byte_Array; Offset : Natural) return Interfaces.Unsigned_32 is
   begin
      return Interfaces.Unsigned_32 (Octet (Bytes, Offset))
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Octet (Bytes, Offset + 1)), 8)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Octet (Bytes, Offset + 2)), 16)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Octet (Bytes, Offset + 3)), 24);
   end U32;

   function U64 (Bytes : Zlib.Byte_Array; Offset : Natural) return Interfaces.Unsigned_64 is
   begin
      return Interfaces.Unsigned_64 (U32 (Bytes, Offset))
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (U32 (Bytes, Offset + 4)), 32);
   end U64;

   procedure Put16
     (Bytes  : in out Zlib.Byte_Array;
      Offset : Natural;
      Value  : Interfaces.Unsigned_16)
   is
   begin
      Bytes (Bytes'First + Offset) := Zlib.Byte (Value and 16#FF#);
      Bytes (Bytes'First + Offset + 1) :=
        Zlib.Byte (Interfaces.Shift_Right (Value, 8) and 16#FF#);
   end Put16;

   procedure Put32
     (Bytes  : in out Zlib.Byte_Array;
      Offset : Natural;
      Value  : Interfaces.Unsigned_32)
   is
   begin
      Bytes (Bytes'First + Offset) := Zlib.Byte (Value and 16#FF#);
      Bytes (Bytes'First + Offset + 1) :=
        Zlib.Byte (Interfaces.Shift_Right (Value, 8) and 16#FF#);
      Bytes (Bytes'First + Offset + 2) :=
        Zlib.Byte (Interfaces.Shift_Right (Value, 16) and 16#FF#);
      Bytes (Bytes'First + Offset + 3) :=
        Zlib.Byte (Interfaces.Shift_Right (Value, 24) and 16#FF#);
   end Put32;

   procedure Put_Name
     (Bytes  : in out Zlib.Byte_Array;
      Offset : Natural;
      Name   : String)
   is
   begin
      for Index in Name'Range loop
         Bytes (Bytes'First + Offset + Index - Name'First) :=
           Zlib.Byte (Character'Pos (Name (Index)));
      end loop;
   end Put_Name;

   function Signature (Bytes : Zlib.Byte_Array; Offset : Natural) return Interfaces.Unsigned_32 is
   begin
      if not In_Range (Bytes, Offset, 4) then
         return 0;
      end if;
      return U32 (Bytes, Offset);
   end Signature;

   function Find_EOCD (Bytes : Zlib.Byte_Array) return Natural is
      Max_Comment : constant Natural := 65_535;
      First       : Natural := 0;
   begin
      if Bytes'Length < EOCD_Min_Size then
         return Natural'Last;
      end if;

      if Bytes'Length > EOCD_Min_Size + Max_Comment then
         First := Bytes'Length - (EOCD_Min_Size + Max_Comment);
      end if;

      for Offset in reverse First .. Bytes'Length - EOCD_Min_Size loop
         if Signature (Bytes, Offset) = 16#0605_4B50# then
            declare
               Comment_Length : constant Natural := Natural (U16 (Bytes, Offset + 20));
            begin
               if Offset + EOCD_Min_Size + Comment_Length = Bytes'Length then
                  return Offset;
               end if;
            end;
         end if;
      end loop;

      return Natural'Last;
   end Find_EOCD;

   function Name_At
     (Bytes  : Zlib.Byte_Array;
      Offset : Natural;
      Length : Natural)
      return String
   is
      Result : String (1 .. Length);
   begin
      for Index in Result'Range loop
         Result (Index) := Character'Val (Octet (Bytes, Offset + Index - 1));
      end loop;
      return Result;
   end Name_At;

   function Image_Trimmed (Value : Natural) return String is
      Raw : constant String := Natural'Image (Value);
   begin
      if Raw'Length > 0 and then Raw (Raw'First) = ' ' then
         return Raw (Raw'First + 1 .. Raw'Last);
      end if;
      return Raw;
   end Image_Trimmed;

   function ZIP_Metadata
     (Flags       : Interfaces.Unsigned_16;
      Extra_Len   : Natural;
      Comment_Len : Natural;
      Unicode_Path : Boolean;
      UTF8_Name    : Boolean;
      Uses_ZIP64   : Boolean;
      Data_Descriptor : Boolean;
      Descriptor_ZIP64 : Boolean;
      Encrypted    : Boolean;
      Method       : Interfaces.Unsigned_16;
      AES_Present  : Boolean := False;
      AES_Version  : Natural := 0;
      AES_Strength : Natural := 0;
      AES_Method   : Interfaces.Unsigned_16 := 0)
      return String
   is
   begin
      return "zip.flags=" & Image_Trimmed (Natural (Flags))
        & ";zip.method=" & Image_Trimmed (Natural (Method))
        & ";zip.extra_len=" & Image_Trimmed (Extra_Len)
        & ";zip.comment_len=" & Image_Trimmed (Comment_Len)
        & ";zip.data_descriptor=" & (if Data_Descriptor then "true" else "false")
        & ";zip.descriptor_zip64=" & (if Descriptor_ZIP64 then "true" else "false")
        & ";zip.zip64=" & (if Uses_ZIP64 then "true" else "false")
        & ";zip.encrypted=" & (if Encrypted then "true" else "false")
        & (if AES_Present
           then ";zip.aes=true;zip.aes_version=" & Image_Trimmed (AES_Version)
             & ";zip.aes_strength=" & Image_Trimmed (AES_Strength)
             & ";zip.aes_actual_method=" & Image_Trimmed (Natural (AES_Method))
           else ";zip.aes=false")
        & ";zip.unicode_path=" & (if Unicode_Path then "true" else "false")
        & ";zip.utf8_name=" & (if UTF8_Name then "true" else "false")
        & ";zip.legacy_name=" & (if UTF8_Name or else Unicode_Path then "false" else "true");
   end ZIP_Metadata;

   type AES_Extra_Result is record
      Present       : Boolean := False;
      Valid         : Boolean := True;
      Version       : Natural := 0;
      Strength      : Natural := 0;
      Actual_Method : Interfaces.Unsigned_16 := 0;
   end record;

   type Unicode_Path_Result is record
      Present : Boolean := False;
      Valid   : Boolean := True;
      Path    : Unbounded_String;
   end record;

   type ZIP64_Extra_Result is record
      Present       : Boolean := False;
      Valid         : Boolean := True;
      Uncompressed  : Interfaces.Unsigned_64 := 0;
      Compressed    : Interfaces.Unsigned_64 := 0;
      Local_Offset  : Interfaces.Unsigned_64 := 0;
   end record;

   type Descriptor_Result is record
      Valid : Boolean := False;
      ZIP64 : Boolean := False;
      Length : Natural := 0;
   end record;

   type ZIP64_EOCD_Result is record
      Present        : Boolean := False;
      Valid          : Boolean := True;
      Record_Offset  : Interfaces.Unsigned_64 := 0;
      Entries_On_Disk : Interfaces.Unsigned_64 := 0;
      Entries_Total  : Interfaces.Unsigned_64 := 0;
      Directory_Size : Interfaces.Unsigned_64 := 0;
      Directory_Off  : Interfaces.Unsigned_64 := 0;
   end record;

   function Fits_Natural (Value : Interfaces.Unsigned_64) return Boolean is
   begin
      return Value <= Interfaces.Unsigned_64 (Natural'Last);
   end Fits_Natural;

   function Unicode_Path_From_Extra
     (Bytes  : Zlib.Byte_Array;
      Offset : Natural;
      Length : Natural;
      Name   : String)
      return Unicode_Path_Result
   is
      Cursor : Natural := Offset;
      Result : Unicode_Path_Result;
   begin
      while Cursor < Offset + Length loop
         if not In_Range (Bytes, Cursor, 4) then
            Result.Valid := False;
            return Result;
         end if;

         declare
            Header_Id : constant Interfaces.Unsigned_16 := U16 (Bytes, Cursor);
            Data_Len  : constant Natural := Natural (U16 (Bytes, Cursor + 2));
            Data_Off  : constant Natural := Cursor + 4;
         begin
            if Data_Off > Offset + Length
              or else Data_Len > Offset + Length - Data_Off
            then
               Result.Valid := False;
               return Result;
            elsif Header_Id = 16#7075# then
               if Data_Len < 5 or else Octet (Bytes, Data_Off) /= 1 then
                  Result.Valid := False;
                  return Result;
               end if;

               declare
                  Name_Bytes : Zlib.Byte_Array (1 .. Name'Length);
                  State      : Archive.Verification.CRC32.CRC32_State :=
                    Archive.Verification.CRC32.Initial;
               begin
                  for Index in Name'Range loop
                     Name_Bytes (Index - Name'First + 1) :=
                       Zlib.Byte (Character'Pos (Name (Index)));
                  end loop;
                  Archive.Verification.CRC32.Update (State, Name_Bytes);

                  if U32 (Bytes, Data_Off + 1) /=
                    Interfaces.Unsigned_32
                      (Archive.Verification.CRC32.Final (State))
                  then
                     Result.Valid := False;
                     return Result;
                  end if;
               end;
               Result.Present := True;
               Result.Path := To_Unbounded_String
                 (Name_At (Bytes, Data_Off + 5, Data_Len - 5));
               return Result;
            end if;
            Cursor := Data_Off + Data_Len;
         end;
      end loop;
      return Result;
   end Unicode_Path_From_Extra;

   function AES_From_Extra
     (Bytes  : Zlib.Byte_Array;
      Offset : Natural;
      Length : Natural)
      return AES_Extra_Result
   is
      Cursor : Natural := Offset;
      Result : AES_Extra_Result;
   begin
      while Cursor < Offset + Length loop
         if not In_Range (Bytes, Cursor, 4) then
            Result.Valid := False;
            return Result;
         end if;

         declare
            Header_Id : constant Interfaces.Unsigned_16 := U16 (Bytes, Cursor);
            Data_Len  : constant Natural := Natural (U16 (Bytes, Cursor + 2));
            Data_Off  : constant Natural := Cursor + 4;
         begin
            if Data_Off > Offset + Length
              or else Data_Len > Offset + Length - Data_Off
            then
               Result.Valid := False;
               return Result;
            elsif Header_Id = 16#9901# then
               Result.Present := True;
               if Data_Len < 7
                 or else Character'Val (Octet (Bytes, Data_Off + 2)) /= 'A'
                 or else Character'Val (Octet (Bytes, Data_Off + 3)) /= 'E'
               then
                  Result.Valid := False;
                  return Result;
               end if;

               Result.Version := Natural (U16 (Bytes, Data_Off));
               Result.Strength := Natural (Octet (Bytes, Data_Off + 4));
               Result.Actual_Method := U16 (Bytes, Data_Off + 5);
               if Result.Version not in 1 | 2
                 or else Result.Strength not in 1 | 2 | 3
               then
                  Result.Valid := False;
               end if;
               return Result;
            end if;
            Cursor := Data_Off + Data_Len;
         end;
      end loop;
      return Result;
   end AES_From_Extra;

   function ZIP64_From_Extra
     (Bytes        : Zlib.Byte_Array;
      Offset       : Natural;
      Length       : Natural;
      Need_Uncomp  : Boolean;
      Need_Comp    : Boolean;
      Need_Local   : Boolean)
      return ZIP64_Extra_Result
   is
      Cursor : Natural := Offset;
      Result : ZIP64_Extra_Result;
   begin
      while Cursor < Offset + Length loop
         if not In_Range (Bytes, Cursor, 4) then
            Result.Valid := False;
            return Result;
         end if;

         declare
            Header_Id : constant Interfaces.Unsigned_16 := U16 (Bytes, Cursor);
            Data_Len  : constant Natural := Natural (U16 (Bytes, Cursor + 2));
            Data_Off  : constant Natural := Cursor + 4;
            Pos       : Natural := Data_Off;
         begin
            if Data_Off > Offset + Length
              or else Data_Len > Offset + Length - Data_Off
            then
               Result.Valid := False;
               return Result;
            elsif Header_Id = 16#0001# then
               Result.Present := True;
               if Need_Uncomp then
                  if Pos > Data_Off + Data_Len or else Data_Off + Data_Len - Pos < 8 then
                     Result.Valid := False;
                     return Result;
                  end if;
                  Result.Uncompressed := U64 (Bytes, Pos);
                  Pos := Pos + 8;
               end if;
               if Need_Comp then
                  if Pos > Data_Off + Data_Len or else Data_Off + Data_Len - Pos < 8 then
                     Result.Valid := False;
                     return Result;
                  end if;
                  Result.Compressed := U64 (Bytes, Pos);
                  Pos := Pos + 8;
               end if;
               if Need_Local then
                  if Pos > Data_Off + Data_Len or else Data_Off + Data_Len - Pos < 8 then
                     Result.Valid := False;
                     return Result;
                  end if;
                  Result.Local_Offset := U64 (Bytes, Pos);
               end if;
               return Result;
            end if;
            Cursor := Data_Off + Data_Len;
         end;
      end loop;
      if Need_Uncomp or else Need_Comp or else Need_Local then
         Result.Valid := False;
      end if;
      return Result;
   end ZIP64_From_Extra;

   function Name_Equals
     (Bytes  : Zlib.Byte_Array;
      Offset : Natural;
      Name   : String)
      return Boolean
   is
   begin
      if not In_Range (Bytes, Offset, Name'Length) then
         return False;
      end if;

      for Index in Name'Range loop
         if Character'Val (Octet (Bytes, Offset + Index - Name'First)) /= Name (Index) then
            return False;
         end if;
      end loop;
      return True;
   end Name_Equals;

   function Descriptor_At
     (Bytes       : Zlib.Byte_Array;
      Offset      : Natural;
      CRC         : Interfaces.Unsigned_32;
      Compressed  : Interfaces.Unsigned_64;
      Uncompressed : Interfaces.Unsigned_64)
      return Descriptor_Result
   is
   begin
      if Fits_Natural (Compressed)
        and then Fits_Natural (Uncompressed)
      then
         if In_Range (Bytes, Offset, 16)
           and then Signature (Bytes, Offset) = 16#0807_4B50#
           and then U32 (Bytes, Offset + 4) = CRC
           and then Interfaces.Unsigned_64 (U32 (Bytes, Offset + 8)) = Compressed
           and then Interfaces.Unsigned_64 (U32 (Bytes, Offset + 12)) = Uncompressed
         then
            return (Valid => True, ZIP64 => False, Length => 16);
         elsif In_Range (Bytes, Offset, 12)
           and then U32 (Bytes, Offset) = CRC
           and then Interfaces.Unsigned_64 (U32 (Bytes, Offset + 4)) = Compressed
           and then Interfaces.Unsigned_64 (U32 (Bytes, Offset + 8)) = Uncompressed
         then
            return (Valid => True, ZIP64 => False, Length => 12);
         end if;
      end if;

      if In_Range (Bytes, Offset, 24)
        and then Signature (Bytes, Offset) = 16#0807_4B50#
        and then U32 (Bytes, Offset + 4) = CRC
        and then U64 (Bytes, Offset + 8) = Compressed
        and then U64 (Bytes, Offset + 16) = Uncompressed
      then
         return (Valid => True, ZIP64 => True, Length => 24);
      elsif In_Range (Bytes, Offset, 20)
        and then U32 (Bytes, Offset) = CRC
        and then U64 (Bytes, Offset + 4) = Compressed
        and then U64 (Bytes, Offset + 12) = Uncompressed
      then
         return (Valid => True, ZIP64 => True, Length => 20);
      end if;

      return (Valid => False, ZIP64 => False, Length => 0);
   end Descriptor_At;

   function ZIP64_EOCD_At
     (Path      : String;
      EOCD_Abs  : Natural)
      return ZIP64_EOCD_Result
   is
      Locator_Abs : constant Natural := EOCD_Abs - 20;
      Locator     : Zlib.Byte_Array (1 .. 20);
      Locator_Status : Archive.Archives.Errors.Error_Code;
      Header      : Zlib.Byte_Array (1 .. 56);
      Header_Status : Archive.Archives.Errors.Error_Code;
      Result      : ZIP64_EOCD_Result;
   begin
      Read_File_Slice (Path, Locator_Abs, Locator, Locator_Status);
      if Locator_Status /= Archive.Archives.Errors.Ok
        or else Signature (Locator, 0) /= 16#0706_4B50#
      then
         return (Present => False, Valid => True, others => <>);
      end if;

      Result.Present := True;
      Result.Record_Offset := U64 (Locator, 8);

      if U32 (Locator, 4) /= 0
        or else U32 (Locator, 16) /= 1
        or else not Fits_Natural (Result.Record_Offset)
      then
         Result.Valid := False;
         return Result;
      end if;

      declare
         Record_Abs : constant Natural := Natural (Result.Record_Offset);
      begin
         if Record_Abs > Locator_Abs
           or else Locator_Abs - Record_Abs < 56
         then
            Result.Valid := False;
            return Result;
         end if;

         Read_File_Slice (Path, Record_Abs, Header, Header_Status);
         if Header_Status /= Archive.Archives.Errors.Ok
           or else Signature (Header, 0) /= 16#0606_4B50#
           or else U64 (Header, 4) < 44
           or else not Fits_Natural (U64 (Header, 4))
         then
            Result.Valid := False;
            return Result;
         end if;

         declare
            Record_Total : constant Natural := Natural (U64 (Header, 4)) + 12;
         begin
            if Record_Total > Locator_Abs - Record_Abs
              or else Record_Abs + Record_Total /= Locator_Abs
              or else U32 (Header, 16) /= 0
              or else U32 (Header, 20) /= 0
            then
               Result.Valid := False;
               return Result;
            end if;
         end;

         Result.Entries_On_Disk := U64 (Header, 24);
         Result.Entries_Total := U64 (Header, 32);
         Result.Directory_Size := U64 (Header, 40);
         Result.Directory_Off := U64 (Header, 48);
      end;

      return Result;
   exception
      when others =>
         Result.Present := True;
         Result.Valid := False;
         return Result;
   end ZIP64_EOCD_At;

   function Is_Directory_Name (Name : String) return Boolean is
   begin
      return Name'Length > 0 and then Name (Name'Last) = '/';
   end Is_Directory_Name;

   function Compression_For
     (Method : Interfaces.Unsigned_16)
      return Archive.Archives.Entries.Compression_Method
   is
   begin
      case Method is
         when 0 =>
            return Archive.Archives.Entries.Zip_Stored;
         when 8 =>
            return Archive.Archives.Entries.Zip_Deflate;
         when 12 =>
            return Archive.Archives.Entries.BZip2_Compression;
         when 14 =>
            return Archive.Archives.Entries.LZMA_Compression;
         when 20 | 93 =>
            return Archive.Archives.Entries.Zstd_Compression;
         when 98 =>
            return Archive.Archives.Entries.PPMd_Compression;
         when others =>
            return Archive.Archives.Entries.Unsupported_Compression;
      end case;
   end Compression_For;

   function Map_Zlib_Status
     (Status : Zlib.Status_Code)
      return Archive.Archives.Errors.Error_Code
   is
   begin
      case Status is
         when Zlib.Ok =>
            return Archive.Archives.Errors.Ok;
         when Zlib.Unsupported_Method | Zlib.Unsupported_Preset_Dictionary =>
            return Archive.Archives.Errors.Unsupported_Method;
         when Zlib.Unexpected_End_Of_Input | Zlib.Invalid_Header
            | Zlib.Invalid_Block_Type | Zlib.Invalid_Checksum
            | Zlib.Invalid_Stored_Block | Zlib.Invalid_Huffman_Code
            | Zlib.Invalid_Distance =>
            return Archive.Archives.Errors.Invalid_Format;
         when Zlib.Input_File_Error =>
            return Archive.Archives.Errors.Read_Failed;
         when Zlib.Output_File_Error =>
            return Archive.Archives.Errors.Write_Failed;
         when Zlib.Insufficient_Memory =>
            --  zlib ran out of memory holding the decoded payload; report it as a
            --  zlib-layer failure rather than blaming the input as truncated or
            --  corrupt (which zlib's own documentation warns against).
            return Archive.Archives.Errors.Zlib_Failed;
         when Zlib.Password_Required | Zlib.Invalid_Password =>
            --  Encrypted member: no password path here yet, so report a zlib-layer
            --  failure rather than Unsupported_Method (the format is supported).
            --  Give these dedicated codes when archive grows a password prompt.
            return Archive.Archives.Errors.Zlib_Failed;
         when Zlib.Cancelled =>
            --  The caller's cancel stopped the work.
            return Archive.Archives.Errors.Cancelled;
      end case;
   end Map_Zlib_Status;

   function Map_Crypto_Status
     (Status : CryptoLib.Errors.Status)
      return Archive.Archives.Errors.Error_Code
   is
   begin
      case Status is
         when CryptoLib.Errors.Ok =>
            return Archive.Archives.Errors.Ok;
         when CryptoLib.Errors.Unsupported_Feature =>
            return Archive.Archives.Errors.Unsupported_Method;
         when CryptoLib.Errors.Cancelled =>
            return Archive.Archives.Errors.Cancelled;
         when CryptoLib.Errors.Read_Failed =>
            return Archive.Archives.Errors.Read_Failed;
         when CryptoLib.Errors.Write_Failed =>
            return Archive.Archives.Errors.Write_Failed;
         when others =>
            return Archive.Archives.Errors.Invalid_Format;
      end case;
   end Map_Crypto_Status;

   function Metadata_Natural
     (Item    : Archive.Archives.Entries.Archive_Entry;
      Key     : String;
      Default : Natural := 0)
      return Natural
   is
      Meta    : constant String := To_String (Item.Format_Metadata);
      Pattern : constant String := Key & "=";
      Cursor  : Natural := Meta'First;
   begin
      while Cursor <= Meta'Last loop
         declare
            Start : constant Natural := Cursor;
            Stop  : Natural := Cursor;
         begin
            while Stop <= Meta'Last and then Meta (Stop) /= ';' loop
               Stop := Stop + 1;
            end loop;

            if Stop - Start >= Pattern'Length
              and then Meta (Start .. Start + Pattern'Length - 1) = Pattern
            then
               declare
                  Value : Natural := 0;
               begin
                  for Index in Start + Pattern'Length .. Stop - 1 loop
                     if Meta (Index) not in '0' .. '9' then
                        return Default;
                     end if;
                     Value :=
                       Value * 10
                       + Character'Pos (Meta (Index)) - Character'Pos ('0');
                  end loop;
                  return Value;
               end;
            end if;

            Cursor := Stop + 1;
         end;
      end loop;
      return Default;
   exception
      when others =>
         return Default;
   end Metadata_Natural;

   function AES_Salt_Length (Strength : Natural) return Natural is
   begin
      case Strength is
         when 1 =>
            return 8;
         when 2 =>
            return 12;
         when 3 =>
            return 16;
         when others =>
            return 0;
      end case;
   end AES_Salt_Length;

   function AES_Key_Length (Strength : Natural) return Natural is
   begin
      case Strength is
         when 1 =>
            return 16;
         when 2 =>
            return 24;
         when 3 =>
            return 32;
         when others =>
            return 0;
      end case;
   end AES_Key_Length;

   function AES_Algorithm (Strength : Natural) return String is
   begin
      case Strength is
         when 1 =>
            return "aes128";
         when 2 =>
            return "aes192";
         when 3 =>
            return "aes256";
         when others =>
            return "";
      end case;
   end AES_Algorithm;

   function To_Stream
     (Bytes : Zlib.Byte_Array)
      return Ada.Streams.Stream_Element_Array
   is
      Result : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Bytes'Length));
   begin
      for Index in Bytes'Range loop
         Result
           (Ada.Streams.Stream_Element_Offset (Index - Bytes'First + 1)) :=
             Ada.Streams.Stream_Element (Bytes (Index));
      end loop;
      return Result;
   end To_Stream;

   function To_Bytes
     (Bytes : Ada.Streams.Stream_Element_Array)
      return Zlib.Byte_Array
   is
      Result : Zlib.Byte_Array (1 .. Natural (Bytes'Length));
   begin
      for Index in Result'Range loop
         Result (Index) :=
           Zlib.Byte
             (Bytes
                (Bytes'First
                 + Ada.Streams.Stream_Element_Offset (Index - Result'First)));
      end loop;
      return Result;
   end To_Bytes;

   function Password_Stream
     (Password : String)
      return Ada.Streams.Stream_Element_Array
   is
      Result : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Password'Length));
   begin
      for Index in Password'Range loop
         Result
           (Ada.Streams.Stream_Element_Offset (Index - Password'First + 1)) :=
             Ada.Streams.Stream_Element (Character'Pos (Password (Index)));
      end loop;
      return Result;
   end Password_Stream;

   function AES_Decrypt_Wire
     (Wire     : Zlib.Byte_Array;
      Strength : Natural;
      Password : String;
      Status   : out Archive.Archives.Errors.Error_Code)
      return Zlib.Byte_Array
   is
      Salt_Length : constant Natural := AES_Salt_Length (Strength);
      Key_Length  : constant Natural := AES_Key_Length (Strength);
      Header_Length : constant Natural := Salt_Length + ZIP_AES_Verifier_Length;
   begin
      if Salt_Length = 0
        or else Key_Length = 0
        or else Wire'Length < Header_Length + ZIP_AES_Authentication_Length
      then
         Status := Archive.Archives.Errors.Invalid_Format;
         return [];
      end if;

      declare
         Cipher_Length : constant Natural :=
           Wire'Length - Header_Length - ZIP_AES_Authentication_Length;
         Salt : constant Ada.Streams.Stream_Element_Array :=
           To_Stream (Wire (Wire'First .. Wire'First + Salt_Length - 1));
         Ciphertext : constant Ada.Streams.Stream_Element_Array :=
           To_Stream
             (Wire
                (Wire'First + Header_Length
                 .. Wire'First + Header_Length + Cipher_Length - 1));
         Password_Data : constant Ada.Streams.Stream_Element_Array :=
           Password_Stream (Password);
         Derived : constant Ada.Streams.Stream_Element_Array :=
           CryptoLib.Macs.PBKDF2_HMAC_SHA1
             (Password_Data, Salt, 1_000, Key_Length * 2 + 2);
         Auth : constant CryptoLib.Macs.HMAC_SHA1_Digest :=
           CryptoLib.Macs.HMAC_SHA1
             (Derived
                (Derived'First + Ada.Streams.Stream_Element_Offset (Key_Length)
                 .. Derived'First
                    + Ada.Streams.Stream_Element_Offset (Key_Length * 2 - 1)),
              Ciphertext);
         Plain : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Cipher_Length));
         Crypto_Status : CryptoLib.Errors.Status;
      begin
         if Zlib.Byte (Derived (Derived'Last - 1)) /=
              Wire (Wire'First + Salt_Length)
           or else Zlib.Byte (Derived (Derived'Last)) /=
              Wire (Wire'First + Salt_Length + 1)
         then
            Status := Archive.Archives.Errors.Invalid_Format;
            return [];
         end if;

         for Index in 1 .. ZIP_AES_Authentication_Length loop
            if Zlib.Byte (Auth (Index)) /=
              Wire (Wire'First + Header_Length + Cipher_Length + Index - 1)
            then
               Status := Archive.Archives.Errors.Invalid_Format;
               return [];
            end if;
         end loop;

         Crypto_Status :=
           CryptoLib.Ciphers.Apply_ZIP_AES_CTR
             (AES_Algorithm (Strength),
              Derived
                (Derived'First
                 .. Derived'First
                    + Ada.Streams.Stream_Element_Offset (Key_Length - 1)),
              Ciphertext,
              Plain);
         Status := Map_Crypto_Status (Crypto_Status);
         if Status /= Archive.Archives.Errors.Ok then
            return [];
         end if;
         return To_Bytes (Plain);
      end;
   exception
      when Storage_Error =>
         Status := Archive.Archives.Errors.Limit_Exceeded;
         return [];
      when others =>
         Status := Archive.Archives.Errors.Invalid_Format;
         return [];
   end AES_Decrypt_Wire;

   function Synthetic_ZIP_External_Image
     (Entry_Name   : String;
      Method       : Interfaces.Unsigned_16;
      Payload      : Zlib.Byte_Array;
      CRC          : Interfaces.Unsigned_32;
      Uncompressed : Natural)
      return Zlib.Byte_Array
   is
      Central_Offset : constant Natural := 30 + Entry_Name'Length + Payload'Length;
      Central_Size   : constant Natural := 46 + Entry_Name'Length;
      EOCD_Offset    : constant Natural := Central_Offset + Central_Size;
      Total          : constant Natural := EOCD_Offset + 22;
      Result         : Zlib.Byte_Array (1 .. Total) := [others => 0];
   begin
      Put32 (Result, 0, 16#0403_4B50#);
      Put16 (Result, 4, 20);
      Put16 (Result, 6, 0);
      Put16 (Result, 8, Method);
      Put32 (Result, 14, CRC);
      Put32 (Result, 18, Interfaces.Unsigned_32 (Payload'Length));
      Put32 (Result, 22, Interfaces.Unsigned_32 (Uncompressed));
      Put16 (Result, 26, Interfaces.Unsigned_16 (Entry_Name'Length));
      Put16 (Result, 28, 0);
      Put_Name (Result, 30, Entry_Name);
      for Index in Payload'Range loop
         Result
           (Result'First + 30 + Entry_Name'Length + Index - Payload'First) :=
           Payload (Index);
      end loop;

      Put32 (Result, Central_Offset, 16#0201_4B50#);
      Put16 (Result, Central_Offset + 4, 20);
      Put16 (Result, Central_Offset + 6, 20);
      Put16 (Result, Central_Offset + 8, 0);
      Put16 (Result, Central_Offset + 10, Method);
      Put32 (Result, Central_Offset + 16, CRC);
      Put32
        (Result, Central_Offset + 20, Interfaces.Unsigned_32 (Payload'Length));
      Put32
        (Result, Central_Offset + 24, Interfaces.Unsigned_32 (Uncompressed));
      Put16
        (Result, Central_Offset + 28,
         Interfaces.Unsigned_16 (Entry_Name'Length));
      Put32 (Result, Central_Offset + 42, 0);
      Put_Name (Result, Central_Offset + 46, Entry_Name);

      Put32 (Result, EOCD_Offset, 16#0605_4B50#);
      Put16 (Result, EOCD_Offset + 8, 1);
      Put16 (Result, EOCD_Offset + 10, 1);
      Put32 (Result, EOCD_Offset + 12, Interfaces.Unsigned_32 (Central_Size));
      Put32 (Result, EOCD_Offset + 16, Interfaces.Unsigned_32 (Central_Offset));
      return Result;
   end Synthetic_ZIP_External_Image;

   function Resident_Bytes (Item : Archive.Archives.Entries.Archive_Entry) return Natural is
      Allocation_Header : constant := 32;
      Strings : constant Natural :=
        Length (Item.Original_Path) + Length (Item.Display_Name) + Length (Item.Comment)
        + Length (Item.Format_Metadata) + Length (Item.Owner_Name) + Length (Item.Group_Name)
        + Length (Item.Permissions) + Length (Item.Modified_Time) + Length (Item.Link_Target);
   begin
      return Archive.Archives.Entries.Archive_Entry'Size / 8 + 9 * Allocation_Header + Strings;
   end Resident_Bytes;

   function Index_File (Path : String) return Zip_Index_Result is
   begin
      return Index_File (Path, Natural'Last, Natural'Last, Natural'Last, null);
   end Index_File;

   function Index_File
     (Path : String;
      Max_Entries, Max_Metadata, Max_Name : Natural;
      Cancelled : access function return Boolean;
      Max_Resident : Natural := Natural'Last) return Zip_Index_Result is
      Size      : constant Ada.Directories.File_Size := Ada.Directories.Size (Path);
      Resident  : Natural := 0;
      Size_N    : Natural;
      Tail_Size : Natural;
   begin
      if Size > Ada.Directories.File_Size (Natural'Last) then
         return
           (Status  => Archive.Archives.Errors.Limit_Exceeded,
            Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
      end if;

      Size_N := Natural (Size);
      if Size_N < EOCD_Min_Size then
         return
           (Status  => Archive.Archives.Errors.Invalid_Format,
            Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
      end if;

      Tail_Size := Natural'Min (Size_N, Max_EOCD_Search);

      declare
         Tail_Offset : constant Natural := Size_N - Tail_Size;
         Tail_Bytes  : Zlib.Byte_Array (1 .. Tail_Size);
         Tail_Status : Archive.Archives.Errors.Error_Code;
         EOCD_Rel    : Natural;
         EOCD_Abs    : Natural;
      begin
         Read_File_Slice (Path, Tail_Offset, Tail_Bytes, Tail_Status);
         if Tail_Status /= Archive.Archives.Errors.Ok then
            return
              (Status  => Tail_Status,
               Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
         end if;

         EOCD_Rel := Find_EOCD (Tail_Bytes);
         if EOCD_Rel = Natural'Last then
            return
              (Status  => Archive.Archives.Errors.Invalid_Format,
               Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
         end if;

         EOCD_Abs := Tail_Offset + EOCD_Rel;

         declare
            ZIP64_EOCD : constant ZIP64_EOCD_Result :=
              (if EOCD_Abs >= 20
               then ZIP64_EOCD_At (Path, EOCD_Abs)
               else (Present => False, Valid => True, others => <>));
         begin
            if not ZIP64_EOCD.Valid then
               return
                 (Status  => Archive.Archives.Errors.Invalid_Format,
                  Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
            end if;

            if U16 (Tail_Bytes, EOCD_Rel + 4) /= 0
              or else U16 (Tail_Bytes, EOCD_Rel + 6) /= 0
            then
               return
                 (Status  => Archive.Archives.Errors.Unsupported_Format,
                  Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
            end if;

            declare
               Entries_On_Disk_Raw : constant Interfaces.Unsigned_16 :=
                 U16 (Tail_Bytes, EOCD_Rel + 8);
               Entries_Total_Raw   : constant Interfaces.Unsigned_16 :=
                 U16 (Tail_Bytes, EOCD_Rel + 10);
               Directory_Size_Raw  : constant Interfaces.Unsigned_32 :=
                 U32 (Tail_Bytes, EOCD_Rel + 12);
               Directory_Off_Raw   : constant Interfaces.Unsigned_32 :=
                 U32 (Tail_Bytes, EOCD_Rel + 16);
               Archive_Comment     : constant Natural :=
                 Natural (U16 (Tail_Bytes, EOCD_Rel + 20));
               Result              : Zip_Index_Result;
            begin
               if not ZIP64_EOCD.Present
                 and then
                   (Entries_On_Disk_Raw = 16#FFFF#
                    or else Entries_Total_Raw = 16#FFFF#
                    or else Directory_Size_Raw = 16#FFFF_FFFF#
                    or else Directory_Off_Raw = 16#FFFF_FFFF#)
               then
                  return
                    (Status  => Archive.Archives.Errors.Unsupported_Format,
                     Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
               elsif ZIP64_EOCD.Present
                 and then
                   (ZIP64_EOCD.Entries_On_Disk /= ZIP64_EOCD.Entries_Total
                    or else not Fits_Natural (ZIP64_EOCD.Entries_On_Disk)
                    or else not Fits_Natural (ZIP64_EOCD.Entries_Total)
                    or else not Fits_Natural (ZIP64_EOCD.Directory_Size)
                    or else not Fits_Natural (ZIP64_EOCD.Directory_Off))
               then
                  return
                    (Status  => Archive.Archives.Errors.Invalid_Format,
                     Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
               end if;

               declare
                  Entries_On_Disk : constant Natural :=
                    (if ZIP64_EOCD.Present
                     then Natural (ZIP64_EOCD.Entries_On_Disk)
                     else Natural (Entries_On_Disk_Raw));
                  Entries_Total   : constant Natural :=
                    (if ZIP64_EOCD.Present
                     then Natural (ZIP64_EOCD.Entries_Total)
                     else Natural (Entries_Total_Raw));
                  Directory_Size  : constant Natural :=
                    (if ZIP64_EOCD.Present
                     then Natural (ZIP64_EOCD.Directory_Size)
                     else Natural (Directory_Size_Raw));
                  Directory_Off   : constant Natural :=
                    (if ZIP64_EOCD.Present
                     then Natural (ZIP64_EOCD.Directory_Off)
                     else Natural (Directory_Off_Raw));
                  Directory_End   : constant Natural :=
                    (if ZIP64_EOCD.Present
                     then Natural (ZIP64_EOCD.Record_Offset)
                     else EOCD_Abs);
               begin
                  if Entries_Total > Max_Entries or else Directory_Size > Max_Metadata then
                     return
                       (Status  => Archive.Archives.Errors.Limit_Exceeded,
                        Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                  elsif Entries_On_Disk /= Entries_Total then
                     return
                       (Status  => Archive.Archives.Errors.Unsupported_Format,
                        Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                  elsif Directory_Off > Directory_End
                    or else Directory_Size > Directory_End - Directory_Off
                    or else Directory_Off + Directory_Size /= Directory_End
                    or else EOCD_Abs + EOCD_Min_Size + Archive_Comment /= Size_N
                  then
                     return
                       (Status  => Archive.Archives.Errors.Invalid_Format,
                        Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                  end if;

                  declare
                     Cursor : Natural := 0;
                  begin
                     for Ordinal in 0 .. Entries_Total - 1 loop
                        if Cancelled /= null and then Cancelled.all then
                           return
                             (Status  => Archive.Archives.Errors.Cancelled,
                              Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                        end if;
                        if Cursor > Directory_Size
                          or else 46 > Directory_Size - Cursor
                        then
                           return
                             (Status  => Archive.Archives.Errors.Invalid_Format,
                              Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                        end if;

                        declare
                           Central_Header : Zlib.Byte_Array (1 .. 46);
                           Central_Status : Archive.Archives.Errors.Error_Code;
                        begin
                           Read_File_Slice
                             (Path,
                              Directory_Off + Cursor,
                              Central_Header,
                              Central_Status);
                           if Central_Status /= Archive.Archives.Errors.Ok then
                              return
                                (Status  => Central_Status,
                                 Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                           elsif Signature (Central_Header, 0) /= 16#0201_4B50# then
                              return
                                (Status  => Archive.Archives.Errors.Invalid_Format,
                                 Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                           end if;

                           declare
                              Flags      : constant Interfaces.Unsigned_16 :=
                                U16 (Central_Header, 8);
                              Method     : constant Interfaces.Unsigned_16 :=
                                U16 (Central_Header, 10);
                              CRC        : constant Interfaces.Unsigned_32 :=
                                U32 (Central_Header, 16);
                              Comp_Size_Raw : constant Interfaces.Unsigned_32 :=
                                U32 (Central_Header, 20);
                              Uncomp_Raw    : constant Interfaces.Unsigned_32 :=
                                U32 (Central_Header, 24);
                              Name_Len   : constant Natural :=
                                Natural (U16 (Central_Header, 28));
                              Extra_Len  : constant Natural :=
                                Natural (U16 (Central_Header, 30));
                              Comment_Len : constant Natural :=
                                Natural (U16 (Central_Header, 32));
                              Local_Off_Raw : constant Interfaces.Unsigned_32 :=
                                U32 (Central_Header, 42);
                              Metadata_Len : constant Natural :=
                                Name_Len + Extra_Len + Comment_Len;
                           begin
                              if Name_Len > Max_Name or else not Within_Metadata_Limit
                                (Metadata_Len)
                              then
                                 return
                                   (Status  => Archive.Archives.Errors.Limit_Exceeded,
                                    Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                              elsif Metadata_Len > Directory_Size - Cursor - 46
                              then
                                 return
                                   (Status  => Archive.Archives.Errors.Invalid_Format,
                                    Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                              end if;

                              declare
                                 Central_Metadata : Zlib.Byte_Array (1 .. Metadata_Len);
                                 Metadata_Status :
                                   Archive.Archives.Errors.Error_Code;
                              begin
                                 Read_File_Slice
                                   (Path,
                                    Directory_Off + Cursor + 46,
                                    Central_Metadata,
                                    Metadata_Status);
                                 if Metadata_Status /= Archive.Archives.Errors.Ok then
                                    return
                                      (Status  => Metadata_Status,
                                       Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                 end if;

                                 declare
                                    Name : constant String :=
                                      Name_At (Central_Metadata, 0, Name_Len);
                                    Extra_Offset : constant Natural := Name_Len;
                                    Comment_Offset : constant Natural := Extra_Offset + Extra_Len;
                                    Unicode_Name : constant Unicode_Path_Result :=
                                      Unicode_Path_From_Extra
                                        (Central_Metadata, Extra_Offset, Extra_Len, Name);
                                    Central_AES : constant AES_Extra_Result :=
                                      AES_From_Extra
                                        (Central_Metadata, Extra_Offset, Extra_Len);
                                    ZIP64 : constant ZIP64_Extra_Result :=
                                      ZIP64_From_Extra
                                        (Central_Metadata,
                                         Extra_Offset,
                                         Extra_Len,
                                         Need_Uncomp => Uncomp_Raw = 16#FFFF_FFFF#,
                                         Need_Comp   => Comp_Size_Raw = 16#FFFF_FFFF#,
                                         Need_Local  => Local_Off_Raw = 16#FFFF_FFFF#);
                                    Comp_Size_64 : constant Interfaces.Unsigned_64 :=
                                      (if Comp_Size_Raw = 16#FFFF_FFFF#
                                       then ZIP64.Compressed
                                       else Interfaces.Unsigned_64 (Comp_Size_Raw));
                                    Uncomp_64 : constant Interfaces.Unsigned_64 :=
                                      (if Uncomp_Raw = 16#FFFF_FFFF#
                                       then ZIP64.Uncompressed
                                       else Interfaces.Unsigned_64 (Uncomp_Raw));
                                    Local_Off_64 : constant Interfaces.Unsigned_64 :=
                                      (if Local_Off_Raw = 16#FFFF_FFFF#
                                       then ZIP64.Local_Offset
                                       else Interfaces.Unsigned_64 (Local_Off_Raw));
                                    Item : Archive.Archives.Entries.Archive_Entry;
                                 begin
                                    if Ada.Strings.Unbounded.Length (Unicode_Name.Path) > Max_Name then
                                       return
                                         (Status  => Archive.Archives.Errors.Limit_Exceeded,
                                          Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                    elsif not Unicode_Name.Valid
                                      or else not Central_AES.Valid
                                      or else (Method = 99
                                        and then not Central_AES.Present)
                                      or else (Central_AES.Present and then Method /= 99)
                                      or else not ZIP64.Valid
                                      or else not Fits_Natural (Comp_Size_64)
                                      or else not Fits_Natural (Uncomp_64)
                                      or else not Fits_Natural (Local_Off_64)
                                    then
                                       return
                                         (Status  => Archive.Archives.Errors.Invalid_Format,
                                          Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                    end if;

                                    declare
                                       Comp_Size : constant Natural := Natural (Comp_Size_64);
                                       Local_Off : constant Natural := Natural (Local_Off_64);
                                       Local_Header_Bytes : Zlib.Byte_Array (1 .. 30);
                                       Local_Header_Status :
                                         Archive.Archives.Errors.Error_Code;
                                    begin
                                       Read_File_Slice
                                         (Path, Local_Off, Local_Header_Bytes, Local_Header_Status);
                                       if Local_Header_Status /= Archive.Archives.Errors.Ok then
                                          return
                                            (Status  => Local_Header_Status,
                                             Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                       elsif Signature (Local_Header_Bytes, 0) /= 16#0403_4B50#
                                         or else U16 (Local_Header_Bytes, 6) /= Flags
                                         or else U16 (Local_Header_Bytes, 8) /= Method
                                       then
                                          return
                                            (Status  => Archive.Archives.Errors.Invalid_Format,
                                             Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                       end if;

                                       declare
                                          Local_Name_Len : constant Natural :=
                                            Natural (U16 (Local_Header_Bytes, 26));
                                          Local_Extra_Len : constant Natural :=
                                            Natural (U16 (Local_Header_Bytes, 28));
                                       begin
                                          if not Within_Metadata_Limit
                                            (Local_Name_Len + Local_Extra_Len)
                                          then
                                             return
                                               (Status  => Archive.Archives.Errors.Limit_Exceeded,
                                                Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                          elsif Local_Name_Len /= Name_Len then
                                             return
                                               (Status  => Archive.Archives.Errors.Invalid_Format,
                                                Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                          end if;

                                          declare
                                             Local_Name_Extra_Bytes :
                                               Zlib.Byte_Array
                                                 (1 .. Local_Name_Len + Local_Extra_Len);
                                             Local_Name_Extra_Status :
                                               Archive.Archives.Errors.Error_Code;
                                          begin
                                             Read_File_Slice
                                               (Path,
                                                Local_Off + 30,
                                                Local_Name_Extra_Bytes,
                                                Local_Name_Extra_Status);
                                             if Local_Name_Extra_Status /= Archive.Archives.Errors.Ok
                                             then
                                                return
                                                  (Status  => Local_Name_Extra_Status,
                                                   Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                             elsif not Name_Equals
                                               (Local_Name_Extra_Bytes, 0, Name)
                                             then
                                                return
                                                  (Status  => Archive.Archives.Errors.Invalid_Format,
                                                   Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                             end if;

                                             declare
                                                Uses_Data_Descriptor : constant Boolean := (Flags and 8) /= 0;
                                                Local_Comp_Size : constant Interfaces.Unsigned_32 :=
                                                  U32 (Local_Header_Bytes, 18);
                                                Local_Uncomp_Size : constant Interfaces.Unsigned_32 :=
                                                  U32 (Local_Header_Bytes, 22);
                                                Local_ZIP64 : constant ZIP64_Extra_Result :=
                                                  ZIP64_From_Extra
                                                    (Local_Name_Extra_Bytes,
                                                     Local_Name_Len,
                                                     Local_Extra_Len,
                                                     Need_Uncomp => Local_Uncomp_Size = 16#FFFF_FFFF#,
                                                     Need_Comp   => Local_Comp_Size = 16#FFFF_FFFF#,
                                                     Need_Local  => False);
                                                Local_AES : constant AES_Extra_Result :=
                                                  AES_From_Extra
                                                    (Local_Name_Extra_Bytes,
                                                     Local_Name_Len,
                                                     Local_Extra_Len);
                                                Effective_Local_Comp : constant Interfaces.Unsigned_64 :=
                                                  (if Local_Comp_Size = 16#FFFF_FFFF#
                                                   then Local_ZIP64.Compressed
                                                   else Interfaces.Unsigned_64 (Local_Comp_Size));
                                                Effective_Local_Uncomp : constant Interfaces.Unsigned_64 :=
                                                  (if Local_Uncomp_Size = 16#FFFF_FFFF#
                                                   then Local_ZIP64.Uncompressed
                                                   else Interfaces.Unsigned_64 (Local_Uncomp_Size));
                                                Data_Start : constant Natural :=
                                                  Local_Off + 30 + Local_Name_Len + Local_Extra_Len;
                                                Descriptor_Start : constant Natural := Data_Start + Comp_Size;
                                                Descriptor : Descriptor_Result := (others => <>);
                                             begin
                                                if not Local_ZIP64.Valid
                                                  or else not Local_AES.Valid
                                                  or else Local_AES.Present /= Central_AES.Present
                                                  or else
                                                    (Central_AES.Present
                                                     and then
                                                       (Local_AES.Version /= Central_AES.Version
                                                        or else Local_AES.Strength /=
                                                          Central_AES.Strength
                                                        or else Local_AES.Actual_Method /=
                                                          Central_AES.Actual_Method))
                                                then
                                                   return
                                                     (Status  => Archive.Archives.Errors.Invalid_Format,
                                                      Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                                elsif not Uses_Data_Descriptor
                                                  and then
                                                    (Effective_Local_Comp /= Comp_Size_64
                                                     or else Effective_Local_Uncomp /= Uncomp_64)
                                                then
                                                   return
                                                     (Status  => Archive.Archives.Errors.Invalid_Format,
                                                      Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                                elsif Data_Start > Directory_Off
                                                  or else Comp_Size > Directory_Off - Data_Start
                                                  or else Descriptor_Start > Directory_Off
                                                then
                                                   return
                                                     (Status  => Archive.Archives.Errors.Invalid_Format,
                                                      Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                                elsif Uses_Data_Descriptor then
                                                   declare
                                                      Descriptor_Array :
                                                        Zlib.Byte_Array
                                                          (1 .. Natural'Min
                                                             (24,
                                                              Directory_Off
                                                                - Descriptor_Start));
                                                      Descriptor_Status :
                                                        Archive.Archives.Errors.Error_Code;
                                                   begin
                                                      Read_File_Slice
                                                        (Path,
                                                         Descriptor_Start,
                                                         Descriptor_Array,
                                                         Descriptor_Status);
                                                      if Descriptor_Status /= Archive.Archives.Errors.Ok then
                                                         return
                                                           (Status  => Descriptor_Status,
                                                            Entries =>
                                                              Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                                      end if;
                                                      Descriptor :=
                                                        Descriptor_At
                                                          (Descriptor_Array,
                                                           0,
                                                           CRC,
                                                           Comp_Size_64,
                                                           Uncomp_64);
                                                   end;
                                                   if not Descriptor.Valid
                                                     or else Descriptor_Start + Descriptor.Length > Directory_Off
                                                   then
                                                      return
                                                        (Status  => Archive.Archives.Errors.Invalid_Format,
                                                         Entries =>
                                                           Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                                   end if;
                                                end if;

                                                Item.Format_Metadata :=
                                                  To_Unbounded_String
                                                    (ZIP_Metadata
                                                       (Flags, Extra_Len, Comment_Len, Unicode_Name.Present,
                                                        (Flags and 2048) /= 0,
                                                        ZIP64.Present or else Local_ZIP64.Present,
                                                        Uses_Data_Descriptor,
                                                        Uses_Data_Descriptor and then Descriptor.ZIP64,
                                                        (Flags and 1) /= 0,
                                                        Method,
                                                        Central_AES.Present,
                                                        Central_AES.Version,
                                                        Central_AES.Strength,
                                                        Central_AES.Actual_Method));
                                                Item.Data_Offset :=
                                                  (Present => True,
                                                   Value => Archive.Types.Source_Offset (Data_Start));
                                             end;
                                          end;
                                       end;
                                    end;

                                    Item.Id := Archive.Types.No_Entry;
                                    Item.Ordinal := Archive.Types.Archive_Ordinal (Ordinal);
                                    Item.Original_Path := To_Unbounded_String (Name);
                                    Item.Display_Name :=
                                      To_Unbounded_String
                                        (Archive.Archives.Paths.Safe_Display_Name
                                           ((if Unicode_Name.Present
                                             then To_String (Unicode_Name.Path)
                                             else Name)));
                                    if Comment_Len > 0 then
                                       Item.Comment := To_Unbounded_String
                                         (Name_At (Central_Metadata, Comment_Offset, Comment_Len));
                                    end if;
                                    Item.CRC32 := (Present => True, Value => Archive.Types.CRC32_Value (CRC));
                                    Item.Kind :=
                                      (if Is_Directory_Name (Name)
                                       then Archive.Archives.Entries.Directory
                                       else Archive.Archives.Entries.Regular_File);
                                    Item.Compressed :=
                                      (Present => True, Value => Archive.Types.Uncompressed_Size (Comp_Size_64));
                                    Item.Uncompressed :=
                                      (Present => True, Value => Archive.Types.Uncompressed_Size (Uncomp_64));
                                    Item.Method :=
                                      Compression_For
                                        ((if Central_AES.Present
                                          then Central_AES.Actual_Method
                                          else Method));
                                    Item.Encryption :=
                                      (if (Flags and 1) = 0
                                       then Archive.Archives.Entries.Not_Encrypted
                                       elsif Central_AES.Present
                                       then Archive.Archives.Entries.Zip_AES_Encryption
                                       elsif (Flags and 16#40#) /= 0
                                       then Archive.Archives.Entries.Zip_Strong_Encryption
                                       else Archive.Archives.Entries.Zip_Traditional_Encryption);
                                    Item.Integrity :=
                                      (if CRC = 0 and then Uncomp_64 = 0
                                       then Archive.Archives.Entries.Not_Available
                                       else Archive.Archives.Entries.Not_Checked);
                                    Item.Safety := Archive.Archives.Paths.Normalize (Name).Safety;
                                    if Resident_Bytes (Item) > Max_Resident - Resident then
                                       return
                                         (Status  => Archive.Archives.Errors.Limit_Exceeded,
                                          Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
                                    end if;
                                    Resident := Resident + Resident_Bytes (Item);
                                    Result.Entries.Append (Item);
                                 end;

                                 Cursor := Cursor + 46 + Metadata_Len;
                              end;
                           end;
                        end;
                     end loop;

                     if Cursor /= Directory_Size then
                        Result.Status := Archive.Archives.Errors.Invalid_Format;
                     end if;
                  end;
               end;

               return Result;
            end;
         end;
      end;
   exception
      when others =>
         return
           (Status  => Archive.Archives.Errors.Read_Failed,
            Entries => Archive.Archives.Entries.Entry_Vectors.Empty_Vector);
   end Index_File;

   function Stream_Payload_File
     (Path     : String;
      Item     : Archive.Archives.Entries.Archive_Entry;
      Consumer : not null access procedure
        (Bytes : Zlib.Byte_Array;
         Continue : in out Boolean);
      Password : String := "")
      return Stream_Result
   is
      use type Archive.Types.CRC32_Value;
      File : Ada.Streams.Stream_IO.File_Type;
      Chunk_Size : constant Natural := 32_768;
      Traditional_Encrypted : constant Boolean :=
        Item.Encryption = Archive.Archives.Entries.Zip_Traditional_Encryption;
      AES_Encrypted : constant Boolean :=
        Item.Encryption = Archive.Archives.Entries.Zip_AES_Encryption;
      AES_Strength : constant Natural :=
        Metadata_Natural (Item, "zip.aes_strength", 0);
   begin
      if Item.Encryption = Archive.Archives.Entries.Zip_Strong_Encryption
        or else Item.Encryption = Archive.Archives.Entries.Encrypted
        or else Item.Encryption = Archive.Archives.Entries.Unknown_Encryption
        or else (Traditional_Encrypted and then Password'Length = 0)
        or else (AES_Encrypted and then Password'Length = 0)
      then
         return (Status => Archive.Archives.Errors.Unsupported_Method,
                 Integrity => Archive.Archives.Entries.Not_Available,
                 Bytes_Written => 0);
      elsif Item.Method not in Archive.Archives.Entries.Zip_Stored
        | Archive.Archives.Entries.Zip_Deflate
        | Archive.Archives.Entries.BZip2_Compression
        | Archive.Archives.Entries.LZMA_Compression
        | Archive.Archives.Entries.Zstd_Compression
        | Archive.Archives.Entries.PPMd_Compression
      then
         return (Status => Archive.Archives.Errors.Unsupported_Method,
                 Integrity => Archive.Archives.Entries.Not_Available,
                 Bytes_Written => 0);
      elsif not Item.Data_Offset.Present or else not Item.Compressed.Present then
         return (Status => Archive.Archives.Errors.Invalid_Format,
                 Integrity => Archive.Archives.Entries.Not_Available,
                 Bytes_Written => 0);
      elsif Traditional_Encrypted
        and then Item.Compressed.Value <
          Archive.Types.Uncompressed_Size (ZIP_Traditional_Header_Length)
      then
         return (Status => Archive.Archives.Errors.Invalid_Format,
                 Integrity => Archive.Archives.Entries.Failed,
                 Bytes_Written => 0);
      elsif Item.Compressed.Value > Archive.Types.Uncompressed_Size (Natural'Last) then
         return (Status => Archive.Archives.Errors.Limit_Exceeded,
                 Integrity => Archive.Archives.Entries.Not_Available,
                 Bytes_Written => 0);
      end if;

      if Item.Method = Archive.Archives.Entries.Zip_Deflate then
         declare
            Offset : Natural := Natural (Item.Data_Offset.Value);
            Count  : Natural := Natural (Item.Compressed.Value);
            Source_Size : constant Ada.Directories.File_Size := Ada.Directories.Size (Path);
            Remaining : Natural := Count;
            Written : Archive.Types.Uncompressed_Size := 0;
            CRC : Archive.Verification.CRC32.CRC32_State := Archive.Verification.CRC32.Initial;
            Stream : Archive.Compression.Zlib.Inflate_Stream;
            Close_Status : Archive.Compression.Zlib.Stream_Close_Result;
            Crypto : ZIP_Crypto_State;

            procedure Forward_Output
              (Bytes : Zlib.Byte_Array;
               Continue : in out Boolean) is
            begin
               Consumer.all (Bytes, Continue);
               if Continue then
                  Archive.Verification.CRC32.Update (CRC, Bytes);
                  Written := Written + Archive.Types.Uncompressed_Size (Bytes'Length);
               end if;
            end Forward_Output;

            function Emit
              (Step : Archive.Compression.Zlib.Stream_Step_Result)
               return Stream_Result
            is
               Continue : Boolean := True;
            begin
               if Step.Status /= Archive.Archives.Errors.Ok then
                  return
                    (Status => Step.Status,
                     Integrity =>
                       (if Step.Status = Archive.Archives.Errors.Limit_Exceeded
                        then Archive.Archives.Entries.Not_Available
                        else Archive.Archives.Entries.Failed),
                     Bytes_Written => Written);
               elsif Step.Bytes'Length > 0 then
                  Archive.Verification.CRC32.Update (CRC, Step.Bytes);
                  Consumer.all (Step.Bytes, Continue);
                  Written := Written + Archive.Types.Uncompressed_Size (Step.Bytes'Length);
                  if not Continue then
                     return
                       (Status => Archive.Archives.Errors.Cancelled,
                        Integrity => Archive.Archives.Entries.Not_Available,
                        Bytes_Written => Written);
                  end if;
               end if;

               return
                 (Status => Archive.Archives.Errors.Ok,
                  Integrity => Archive.Archives.Entries.Not_Checked,
                  Bytes_Written => Written);
            end Emit;
         begin
            if Ada.Directories.File_Size (Offset) > Source_Size
              or else Ada.Directories.File_Size (Count) >
                Source_Size - Ada.Directories.File_Size (Offset)
            then
               return (Status => Archive.Archives.Errors.Invalid_Format,
                       Integrity => Archive.Archives.Entries.Not_Available,
                       Bytes_Written => 0);
            end if;

            if AES_Encrypted then
               declare
                  Wire : Zlib.Byte_Array (1 .. Count);
                  Read_Status : Archive.Archives.Errors.Error_Code;
               begin
                  Read_File_Slice (Path, Offset, Wire, Read_Status);
                  if Read_Status /= Archive.Archives.Errors.Ok then
                     return (Status => Read_Status,
                             Integrity => Archive.Archives.Entries.Not_Available,
                             Bytes_Written => 0);
                  end if;

                  declare
                     Plain_Compressed : constant Zlib.Byte_Array :=
                       AES_Decrypt_Wire (Wire, AES_Strength, Password, Read_Status);
                     Position : Natural := Plain_Compressed'First;
                  begin
                     if Read_Status /= Archive.Archives.Errors.Ok then
                        return (Status => Read_Status,
                                Integrity => Archive.Archives.Entries.Failed,
                                Bytes_Written => 0);
                     end if;

                     Archive.Compression.Zlib.Open
                       (Stream,
                        Archive.Compression.Zlib.Raw_Deflate,
                        Limits =>
                          (Max_Output_Bytes =>
                             (if Item.Uncompressed.Present
                              then Item.Uncompressed.Value
                              else Archive.Types.Uncompressed_Size
                                (Archive.Resource_Limits.Default_Configured
                                   (Archive.Resource_Limits.Preview_Output_Bytes))),
                           Max_Ratio => 1_000));

                     while Position <= Plain_Compressed'Last loop
                        declare
                           This_Count : constant Natural :=
                             Natural'Min
                               (Chunk_Size,
                                Plain_Compressed'Last - Position + 1);
                           Emitted : constant Stream_Result := Emit
                             (Archive.Compression.Zlib.Append_Chunks
                                (Stream,
                                 Plain_Compressed
                                   (Position .. Position + This_Count - 1),
                                 Forward_Output'Access));
                        begin
                           if Emitted.Status /= Archive.Archives.Errors.Ok then
                              Close_Status := Archive.Compression.Zlib.Close (Stream);
                              return Emitted;
                           end if;
                           Position := Position + This_Count;
                        end;
                     end loop;

                     declare
                        Finished : constant Stream_Result := Emit
                          (Archive.Compression.Zlib.Finish_Chunks
                             (Stream, Forward_Output'Access));
                     begin
                        if Finished.Status /= Archive.Archives.Errors.Ok then
                           Close_Status := Archive.Compression.Zlib.Close (Stream);
                           return Finished;
                        end if;
                     end;

                     Close_Status := Archive.Compression.Zlib.Close (Stream);
                     if Close_Status.Status /= Archive.Archives.Errors.Ok
                       or else not Close_Status.Stream_Ended
                     then
                        return (Status => Archive.Archives.Errors.Invalid_Format,
                                Integrity => Archive.Archives.Entries.Failed,
                                Bytes_Written => Written);
                     elsif Item.Uncompressed.Present
                       and then Written /= Item.Uncompressed.Value
                     then
                        return (Status => Archive.Archives.Errors.Invalid_Format,
                                Integrity => Archive.Archives.Entries.Failed,
                                Bytes_Written => Written);
                     elsif Item.CRC32.Present
                       and then Archive.Verification.CRC32.Final (CRC) /=
                         Item.CRC32.Value
                     then
                        return (Status => Archive.Archives.Errors.Invalid_Format,
                                Integrity => Archive.Archives.Entries.Failed,
                                Bytes_Written => Written);
                     end if;

                     return (Status => Archive.Archives.Errors.Ok,
                             Integrity => Archive.Archives.Entries.Verified,
                             Bytes_Written => Written);
                  end;
               end;
            end if;

            if Traditional_Encrypted then
               declare
                  Header : Zlib.Byte_Array (1 .. ZIP_Traditional_Header_Length);
                  Status : Archive.Archives.Errors.Error_Code;
               begin
                  Crypto := Initialized_Crypto (Password);
                  Read_File_Slice (Path, Offset, Header, Status);
                  if Status /= Archive.Archives.Errors.Ok then
                     return (Status => Status,
                             Integrity => Archive.Archives.Entries.Not_Available,
                             Bytes_Written => 0);
                  end if;

                  Decrypt_In_Place (Crypto, Header);
                  if Header (Header'Last) /= ZIP_Check_Byte (Item) then
                     return (Status => Archive.Archives.Errors.Invalid_Format,
                             Integrity => Archive.Archives.Entries.Failed,
                             Bytes_Written => 0);
                  end if;

                  Offset := Offset + ZIP_Traditional_Header_Length;
                  Count := Count - ZIP_Traditional_Header_Length;
                  Remaining := Count;
               end;
            end if;

            Archive.Compression.Zlib.Open
              (Stream,
               Archive.Compression.Zlib.Raw_Deflate,
               Limits =>
                 (Max_Output_Bytes =>
                    (if Item.Uncompressed.Present
                     then Item.Uncompressed.Value
                     else Archive.Types.Uncompressed_Size
                       (Archive.Resource_Limits.Default_Configured
                          (Archive.Resource_Limits.Preview_Output_Bytes))),
                  Max_Ratio => 1_000));

            Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path, Form => "shared=no");
            Ada.Streams.Stream_IO.Set_Index
              (File, Ada.Streams.Stream_IO.Positive_Count (Offset + 1));

            while Remaining > 0 loop
               declare
                  This_Count : constant Natural := Natural'Min (Chunk_Size, Remaining);
                  Raw : Ada.Streams.Stream_Element_Array
                    (1 .. Ada.Streams.Stream_Element_Offset (This_Count));
                  Last : Ada.Streams.Stream_Element_Offset := 0;
                  Chunk : Zlib.Byte_Array (1 .. This_Count);
               begin
                  Ada.Streams.Stream_IO.Read (File, Raw, Last);
                  if Natural (Last) /= This_Count then
                     Ada.Streams.Stream_IO.Close (File);
                     Close_Status := Archive.Compression.Zlib.Close (Stream);
                     return (Status => Archive.Archives.Errors.Read_Failed,
                             Integrity => Archive.Archives.Entries.Not_Available,
                             Bytes_Written => Written);
                  end if;

                  for Index in Chunk'Range loop
                     Chunk (Index) := Zlib.Byte
                       (Raw (Ada.Streams.Stream_Element_Offset (Index)));
                  end loop;

                  if Traditional_Encrypted then
                     Decrypt_In_Place (Crypto, Chunk);
                  end if;

                  declare
                     Emitted : constant Stream_Result := Emit
                       (Archive.Compression.Zlib.Append_Chunks
                          (Stream, Chunk, Forward_Output'Access));
                  begin
                     if Emitted.Status /= Archive.Archives.Errors.Ok then
                        Ada.Streams.Stream_IO.Close (File);
                        Close_Status := Archive.Compression.Zlib.Close (Stream);
                        return Emitted;
                     end if;
                  end;

                  Remaining := Remaining - This_Count;
               end;
            end loop;

            Ada.Streams.Stream_IO.Close (File);

            declare
               Finished : constant Stream_Result := Emit
                 (Archive.Compression.Zlib.Finish_Chunks (Stream, Forward_Output'Access));
            begin
               if Finished.Status /= Archive.Archives.Errors.Ok then
                  Close_Status := Archive.Compression.Zlib.Close (Stream);
                  return Finished;
               end if;
            end;

            Close_Status := Archive.Compression.Zlib.Close (Stream);
            if Close_Status.Status /= Archive.Archives.Errors.Ok
              or else not Close_Status.Stream_Ended
            then
               return (Status => Archive.Archives.Errors.Invalid_Format,
                       Integrity => Archive.Archives.Entries.Failed,
                       Bytes_Written => Written);
            elsif Item.Uncompressed.Present
              and then Written /= Item.Uncompressed.Value
            then
               return (Status => Archive.Archives.Errors.Invalid_Format,
                       Integrity => Archive.Archives.Entries.Failed,
                       Bytes_Written => Written);
            elsif Item.CRC32.Present
              and then Archive.Verification.CRC32.Final (CRC) /= Item.CRC32.Value
            then
               return (Status => Archive.Archives.Errors.Invalid_Format,
                       Integrity => Archive.Archives.Entries.Failed,
                       Bytes_Written => Written);
            end if;

            return (Status => Archive.Archives.Errors.Ok,
                    Integrity => Archive.Archives.Entries.Verified,
                    Bytes_Written => Written);
         end;
      end if;

      if Item.Method /= Archive.Archives.Entries.Zip_Stored then
         if AES_Encrypted then
            declare
               Offset : constant Natural := Natural (Item.Data_Offset.Value);
               Count  : constant Natural := Natural (Item.Compressed.Value);
               Source_Size : constant Ada.Directories.File_Size :=
                 Ada.Directories.Size (Path);
               Wire : Zlib.Byte_Array (1 .. Count);
               Read_Status : Archive.Archives.Errors.Error_Code;
               Z_Status : Zlib.Status_Code := Zlib.Ok;
            begin
               if Ada.Directories.File_Size (Offset) > Source_Size
                 or else Ada.Directories.File_Size (Count) >
                   Source_Size - Ada.Directories.File_Size (Offset)
               then
                  return (Status => Archive.Archives.Errors.Invalid_Format,
                          Integrity => Archive.Archives.Entries.Not_Available,
                          Bytes_Written => 0);
               elsif not Item.CRC32.Present
                 or else not Item.Uncompressed.Present
                 or else Item.Uncompressed.Value >
                   Archive.Types.Uncompressed_Size (Natural'Last)
               then
                  return (Status => Archive.Archives.Errors.Invalid_Format,
                          Integrity => Archive.Archives.Entries.Failed,
                          Bytes_Written => 0);
               end if;

               Read_File_Slice (Path, Offset, Wire, Read_Status);
               if Read_Status /= Archive.Archives.Errors.Ok then
                  return (Status => Read_Status,
                          Integrity => Archive.Archives.Entries.Not_Available,
                          Bytes_Written => 0);
               end if;

               declare
                  Plain_Compressed : constant Zlib.Byte_Array :=
                    AES_Decrypt_Wire (Wire, AES_Strength, Password, Read_Status);
               begin
                  if Read_Status /= Archive.Archives.Errors.Ok then
                     return (Status => Read_Status,
                             Integrity => Archive.Archives.Entries.Failed,
                             Bytes_Written => 0);
                  end if;

                  declare
                     Synthetic : constant Zlib.Byte_Array :=
                       Synthetic_ZIP_External_Image
                         (To_String (Item.Original_Path),
                          Interfaces.Unsigned_16
                            (Metadata_Natural
                               (Item, "zip.aes_actual_method", 0)),
                          Plain_Compressed,
                          Interfaces.Unsigned_32 (Item.CRC32.Value),
                          Natural (Item.Uncompressed.Value));
                     Payload : constant Zlib.Byte_Array :=
                       Zlib.Extract_ZIP_External_Entry
                         (Synthetic,
                          To_String (Item.Original_Path),
                          "",
                          Z_Status);
                     Continue : Boolean := True;
                     CRC : Archive.Verification.CRC32.CRC32_State :=
                       Archive.Verification.CRC32.Initial;
                  begin
                     if Z_Status /= Zlib.Ok then
                        return (Status => Map_Zlib_Status (Z_Status),
                                Integrity => Archive.Archives.Entries.Failed,
                                Bytes_Written => 0);
                     elsif Archive.Types.Uncompressed_Size (Payload'Length) /=
                       Item.Uncompressed.Value
                     then
                        return
                          (Status => Archive.Archives.Errors.Invalid_Format,
                           Integrity => Archive.Archives.Entries.Failed,
                           Bytes_Written =>
                             Archive.Types.Uncompressed_Size (Payload'Length));
                     end if;

                     Archive.Verification.CRC32.Update (CRC, Payload);
                     if Archive.Verification.CRC32.Final (CRC) /= Item.CRC32.Value
                     then
                        return
                          (Status => Archive.Archives.Errors.Invalid_Format,
                           Integrity => Archive.Archives.Entries.Failed,
                           Bytes_Written =>
                             Archive.Types.Uncompressed_Size (Payload'Length));
                     end if;

                     Consumer.all (Payload, Continue);
                     return
                       (Status =>
                          (if Continue
                           then Archive.Archives.Errors.Ok
                           else Archive.Archives.Errors.Cancelled),
                        Integrity =>
                          (if Continue
                           then Archive.Archives.Entries.Verified
                           else Archive.Archives.Entries.Not_Available),
                        Bytes_Written =>
                          Archive.Types.Uncompressed_Size (Payload'Length));
                  end;
               end;
            end;
         end if;

         declare
            Size : constant Ada.Directories.File_Size := Ada.Directories.Size (Path);
         begin
            if Size > Ada.Directories.File_Size (Natural'Last)
              or else Size > Ada.Directories.File_Size
                (Archive.Resource_Limits.Default_Configured
                   (Archive.Resource_Limits.Temporary_Backing_Bytes))
            then
               return (Status => Archive.Archives.Errors.Limit_Exceeded,
                       Integrity => Archive.Archives.Entries.Not_Available,
                       Bytes_Written => 0);
            end if;
         end;

         declare
            Source : constant Archive.Archives.Streams.Buffered_Source :=
              Archive.Archives.Streams.Read_Bounded
                (Path, Positive'Max (1, Positive (Ada.Directories.Size (Path))));
            Status : Zlib.Status_Code := Zlib.Ok;
         begin
            if Source.Status /= Archive.Archives.Errors.Ok then
               return (Status => Source.Status,
                       Integrity => Archive.Archives.Entries.Not_Available,
                       Bytes_Written => 0);
            end if;

            declare
               Payload : constant Zlib.Byte_Array :=
                 Zlib.Extract_ZIP_External_Entry
                   (Source.Bytes, To_String (Item.Original_Path), Password, Status);
               Continue : Boolean := True;
               CRC : Archive.Verification.CRC32.CRC32_State :=
                 Archive.Verification.CRC32.Initial;
            begin
               if Status /= Zlib.Ok then
                  return (Status => Map_Zlib_Status (Status),
                          Integrity => Archive.Archives.Entries.Failed,
                          Bytes_Written => 0);
               elsif Item.Uncompressed.Present
                 and then Archive.Types.Uncompressed_Size (Payload'Length) /=
                   Item.Uncompressed.Value
               then
                  return (Status => Archive.Archives.Errors.Invalid_Format,
                          Integrity => Archive.Archives.Entries.Failed,
                          Bytes_Written => Archive.Types.Uncompressed_Size (Payload'Length));
               end if;

               Archive.Verification.CRC32.Update (CRC, Payload);
               if Item.CRC32.Present
                 and then Archive.Verification.CRC32.Final (CRC) /= Item.CRC32.Value
               then
                  return (Status => Archive.Archives.Errors.Invalid_Format,
                          Integrity => Archive.Archives.Entries.Failed,
                          Bytes_Written => Archive.Types.Uncompressed_Size (Payload'Length));
               end if;

               Consumer.all (Payload, Continue);
               return
                 (Status =>
                    (if Continue then Archive.Archives.Errors.Ok else Archive.Archives.Errors.Cancelled),
                  Integrity =>
                    (if Continue
                     then Archive.Archives.Entries.Verified
                     else Archive.Archives.Entries.Not_Available),
                  Bytes_Written => Archive.Types.Uncompressed_Size (Payload'Length));
            end;
         end;
      end if;

      declare
         Offset : Natural := Natural (Item.Data_Offset.Value);
         Count  : Natural := Natural (Item.Compressed.Value);
         Source_Size : constant Ada.Directories.File_Size := Ada.Directories.Size (Path);
         Remaining : Natural := Count;
         Written : Archive.Types.Uncompressed_Size := 0;
         CRC : Archive.Verification.CRC32.CRC32_State := Archive.Verification.CRC32.Initial;
         Crypto : ZIP_Crypto_State;
      begin
         if Ada.Directories.File_Size (Offset) > Source_Size
           or else Ada.Directories.File_Size (Count) >
             Source_Size - Ada.Directories.File_Size (Offset)
         then
            return (Status => Archive.Archives.Errors.Invalid_Format,
                    Integrity => Archive.Archives.Entries.Not_Available,
                    Bytes_Written => 0);
         end if;

         if AES_Encrypted then
            declare
               Wire : Zlib.Byte_Array (1 .. Count);
               Read_Status : Archive.Archives.Errors.Error_Code;
            begin
               Read_File_Slice (Path, Offset, Wire, Read_Status);
               if Read_Status /= Archive.Archives.Errors.Ok then
                  return (Status => Read_Status,
                          Integrity => Archive.Archives.Entries.Not_Available,
                          Bytes_Written => 0);
               end if;

               declare
                  Plain : constant Zlib.Byte_Array :=
                    AES_Decrypt_Wire (Wire, AES_Strength, Password, Read_Status);
                  Continue : Boolean := True;
               begin
                  if Read_Status /= Archive.Archives.Errors.Ok then
                     return (Status => Read_Status,
                             Integrity => Archive.Archives.Entries.Failed,
                             Bytes_Written => 0);
                  end if;

                  Archive.Verification.CRC32.Update (CRC, Plain);
                  Consumer.all (Plain, Continue);
                  Written :=
                    Written + Archive.Types.Uncompressed_Size (Plain'Length);
                  if not Continue then
                     return (Status => Archive.Archives.Errors.Cancelled,
                             Integrity => Archive.Archives.Entries.Not_Available,
                             Bytes_Written => Written);
                  elsif Item.Uncompressed.Present
                    and then Written /= Item.Uncompressed.Value
                  then
                     return (Status => Archive.Archives.Errors.Invalid_Format,
                             Integrity => Archive.Archives.Entries.Failed,
                             Bytes_Written => Written);
                  elsif Item.CRC32.Present
                    and then Archive.Verification.CRC32.Final (CRC) /=
                      Item.CRC32.Value
                  then
                     return (Status => Archive.Archives.Errors.Invalid_Format,
                             Integrity => Archive.Archives.Entries.Failed,
                             Bytes_Written => Written);
                  end if;

                  return (Status => Archive.Archives.Errors.Ok,
                          Integrity => Archive.Archives.Entries.Verified,
                          Bytes_Written => Written);
               end;
            end;
         end if;

         if Traditional_Encrypted then
            declare
               Header : Zlib.Byte_Array (1 .. ZIP_Traditional_Header_Length);
               Status : Archive.Archives.Errors.Error_Code;
            begin
               Crypto := Initialized_Crypto (Password);
               Read_File_Slice (Path, Offset, Header, Status);
               if Status /= Archive.Archives.Errors.Ok then
                  return (Status => Status,
                          Integrity => Archive.Archives.Entries.Not_Available,
                          Bytes_Written => 0);
               end if;

               Decrypt_In_Place (Crypto, Header);
               if Header (Header'Last) /= ZIP_Check_Byte (Item) then
                  return (Status => Archive.Archives.Errors.Invalid_Format,
                          Integrity => Archive.Archives.Entries.Failed,
                          Bytes_Written => 0);
               end if;

               Offset := Offset + ZIP_Traditional_Header_Length;
               Count := Count - ZIP_Traditional_Header_Length;
               Remaining := Count;
            end;
         end if;

         Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path, Form => "shared=no");
         Ada.Streams.Stream_IO.Set_Index
           (File, Ada.Streams.Stream_IO.Positive_Count (Offset + 1));

         while Remaining > 0 loop
            declare
               This_Count : constant Natural := Natural'Min (Chunk_Size, Remaining);
               Raw : Ada.Streams.Stream_Element_Array
                 (1 .. Ada.Streams.Stream_Element_Offset (This_Count));
               Last : Ada.Streams.Stream_Element_Offset := 0;
               Chunk : Zlib.Byte_Array (1 .. This_Count);
               Continue : Boolean := True;
            begin
               Ada.Streams.Stream_IO.Read (File, Raw, Last);
               if Natural (Last) /= This_Count then
                  Ada.Streams.Stream_IO.Close (File);
                  return (Status => Archive.Archives.Errors.Read_Failed,
                          Integrity => Archive.Archives.Entries.Not_Available,
                          Bytes_Written => Written);
               end if;

               for Index in Chunk'Range loop
                  Chunk (Index) := Zlib.Byte
                    (Raw (Ada.Streams.Stream_Element_Offset (Index)));
               end loop;

               if Traditional_Encrypted then
                  Decrypt_In_Place (Crypto, Chunk);
               end if;

               Archive.Verification.CRC32.Update (CRC, Chunk);
               Consumer.all (Chunk, Continue);
               Written := Written + Archive.Types.Uncompressed_Size (Chunk'Length);
               Remaining := Remaining - This_Count;

               if not Continue then
                  Ada.Streams.Stream_IO.Close (File);
                  return (Status => Archive.Archives.Errors.Cancelled,
                          Integrity => Archive.Archives.Entries.Not_Available,
                          Bytes_Written => Written);
               end if;
            end;
         end loop;

         Ada.Streams.Stream_IO.Close (File);

         if Item.CRC32.Present
           and then Archive.Verification.CRC32.Final (CRC) /= Item.CRC32.Value
         then
            return (Status => Archive.Archives.Errors.Invalid_Format,
                    Integrity => Archive.Archives.Entries.Failed,
                    Bytes_Written => Written);
         end if;

         return (Status => Archive.Archives.Errors.Ok,
                 Integrity => Archive.Archives.Entries.Verified,
                 Bytes_Written => Written);
      end;
   exception
      when others =>
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         return (Status => Archive.Archives.Errors.Read_Failed,
                 Integrity => Archive.Archives.Entries.Not_Available,
                 Bytes_Written => 0);
   end Stream_Payload_File;
end Archive.Archives.Readers.Zip;
