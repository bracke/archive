with Archive.Archives.Byte_Sources;
with Archive.Archives.Entries;
with Archive.Archives.Errors;
with Archive.Types;
with Zlib;

package Archive.Archives.Readers.Zip is
   type Zip_Index_Result is record
      Status  : Archive.Archives.Errors.Error_Code := Archive.Archives.Errors.Ok;
      Entries : Archive.Archives.Entries.Entry_Vectors.Vector;
   end record;

   function Index_File (Path : String) return Zip_Index_Result;

   --  The memory an entry of the index holds: the record, its strings and a
   --  heap allocation header for each of them. Max_Resident bounds the sum.
   function Resident_Bytes (Item : Archive.Archives.Entries.Archive_Entry) return Natural;

   --  Bound entry count, directory bytes, individual path bytes and, by
   --  Resident_Bytes, the memory of the entry list built. Poll Cancelled
   --  before each entry and discard partial results on failure: exceeding a
   --  bound gives Limit_Exceeded and no entries.
   function Index_File
     (Path : String;
      Max_Entries, Max_Metadata, Max_Name : Natural;
      Cancelled : access function return Boolean;
      Max_Resident : Natural := Natural'Last) return Zip_Index_Result;

   --  Index_File's bounded form, reading only through Input: a file the
   --  caller holds open is never reopened by name. Index_File reads its Path
   --  through a Byte_Sources.Path_Source.
   function Index_Source
     (Input : in out Archive.Archives.Byte_Sources.Byte_Source'Class;
      Max_Entries, Max_Metadata, Max_Name : Natural;
      Cancelled : access function return Boolean;
      Max_Resident : Natural := Natural'Last) return Zip_Index_Result;

   type Payload_Chunk_Consumer is access procedure
     (Bytes : Zlib.Byte_Array;
      Continue : in out Boolean);

   type Stream_Result is record
      Status    : Archive.Archives.Errors.Error_Code := Archive.Archives.Errors.Ok;
      Integrity : Archive.Archives.Entries.Integrity_State :=
        Archive.Archives.Entries.Not_Checked;
      Bytes_Written : Archive.Types.Uncompressed_Size := 0;
   end record;

   function Stream_Payload_File
     (Path     : String;
      Item     : Archive.Archives.Entries.Archive_Entry;
      Consumer : not null access procedure
        (Bytes : Zlib.Byte_Array;
         Continue : in out Boolean);
      Password : String := "")
      return Stream_Result;

   --  Stream_Payload_File, reading only through Input.
   function Stream_Payload_Source
     (Input    : in out Archive.Archives.Byte_Sources.Byte_Source'Class;
      Item     : Archive.Archives.Entries.Archive_Entry;
      Consumer : not null access procedure
        (Bytes : Zlib.Byte_Array;
         Continue : in out Boolean);
      Password : String := "")
      return Stream_Result;
end Archive.Archives.Readers.Zip;
