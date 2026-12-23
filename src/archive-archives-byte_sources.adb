with Ada.Streams;
with Ada.Streams.Stream_IO;

package body Archive.Archives.Byte_Sources is
   use type Archive.Archives.Errors.Error_Code;
   use type Ada.Streams.Stream_Element_Offset;

   overriding function Size (Input : in out Path_Source) return Ada.Directories.File_Size is
     (Ada.Directories.Size (Input.Path));

   overriding procedure Read
     (Input  : in out Path_Source;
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
         Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Input.Path, Form => "shared=no");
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
   end Read;
end Archive.Archives.Byte_Sources;
