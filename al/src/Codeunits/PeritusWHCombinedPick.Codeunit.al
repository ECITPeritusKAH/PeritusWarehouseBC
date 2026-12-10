codeunit 91121 "PeritusWH Combined Pick"
{
    // The standard pick report commits; keep shipment changes and pick creation in one transaction.
    [CommitBehavior(CommitBehavior::Ignore)]
    procedure Create(Pattern: Record "PeritusWH Pick Pattern"; var PickNo: Code[20]; var ShipmentCount: Integer)
    var
        Candidates: Record "Warehouse Shipment Header" temporary;
        Shipment: Record "Warehouse Shipment Header";
        ShipmentLine: Record "Warehouse Shipment Line";
        Location: Record Location;
        BoxBin: Record Bin;
        WorksheetLine: Record "Whse. Worksheet Line";
        WorksheetCreate: Codeunit "Whse. Worksheet-Create";
        ShipmentRelease: Codeunit "Whse.-Shipment Release";
        Matching: Codeunit "PeritusWH Pick Matching";
        CreatePick: Report "Create Pick";
        SortMethod: Enum "Whse. Activity Sorting Method";
        BoxNo: Integer;
    begin
        Clear(PickNo);
        ShipmentCount := 0;
        Pattern.TestField(Enabled, true);
        Pattern.TestField("Location Code");
        Pattern.TestField("Order Count");
        if Pattern."Order Count" < 1 then
            Error(OrderCountErr, Pattern.Code);
        Location.Get(Pattern."Location Code");
        Location.TestField("Require Shipment", true);
        Location.TestField("Require Pick", true);
        Location.TestField("Bin Mandatory", true);
        if Location."Directed Put-away and Pick" then
            Pattern.TestField("Box Zone Code");

        Shipment.LockTable();
        ShipmentLine.LockTable();
        Matching.FindMatching(Pattern, Pattern."Order Count", Candidates);
        if Candidates.IsEmpty() then
            Error(NoShipmentsErr, Pattern.Code);

        PrepareWorksheet(Location.Code, WorksheetLine);
        ShipmentRelease.SetSuppressCommit(true);
        Candidates.SetCurrentKey("Shipment Date");
        Candidates.FindSet();
        repeat
            Shipment.Get(Candidates."No.");
            NextBox(Pattern, BoxNo, BoxBin);
            ShipmentRelease.Reopen(Shipment);
            Shipment.SetHideValidationDialog(true);
            if Shipment."Zone Code" <> BoxBin."Zone Code" then
                Shipment.Validate("Zone Code", BoxBin."Zone Code");
            Shipment.Validate("Bin Code", BoxBin.Code);
            Shipment.Modify(true);

            ShipmentLine.SetRange("No.", Shipment."No.");
            ShipmentLine.FindSet(true);
            repeat
                if ShipmentLine."Assemble to Order" then
                    Error(AssemblyNotSupportedErr, Shipment."No.", ShipmentLine."Line No.");
                if ShipmentLine."Zone Code" <> BoxBin."Zone Code" then
                    ShipmentLine.Validate("Zone Code", BoxBin."Zone Code");
                ShipmentLine.Validate("Bin Code", BoxBin.Code);
                ShipmentLine.Modify(true);
            until ShipmentLine.Next() = 0;
            ShipmentRelease.Release(Shipment);

            ShipmentLine.FindSet();
            repeat
                if ShipmentLine."Qty. Outstanding (Base)" <= 0 then
                    Error(NoOutstandingErr, Shipment."No.", ShipmentLine."Line No.");
                ShipmentLine.CalcFields("Pick Qty.", "Pick Qty. (Base)");
                if not WorksheetCreate.FromWhseShptLine(WorksheetLine."Worksheet Template Name", WorksheetLine.Name, ShipmentLine) then
                    Error(WorksheetLineErr, Shipment."No.", ShipmentLine."Line No.");
            until ShipmentLine.Next() = 0;
            ShipmentCount += 1;
        until Candidates.Next() = 0;

        CheckWorksheet(WorksheetLine);
        WorksheetLine.FindFirst();
        CreatePick.SetWkshPickLine(WorksheetLine);
        CreatePick.InitializeReport('', 0, 0, SortMethod::None, false, false, false, false, false, false, false, false, false);
        CreatePick.UseRequestPage(false);
        CreatePick.RunModal();
        if not WorksheetLine.IsEmpty() then
            Error(IncompletePickErr);
        VerifyPick(Candidates, PickNo);
    end;

    local procedure PrepareWorksheet(LocationCode: Code[10]; var WorksheetLine: Record "Whse. Worksheet Line")
    var
        Template: Record "Whse. Worksheet Template";
        WorksheetName: Record "Whse. Worksheet Name";
        TemplateName: Label 'PWHBOX', Locked = true;
    begin
        Template.LockTable();
        if not Template.Get(TemplateName) then begin
            Template.Init();
            Template.Name := TemplateName;
            Template.Validate(Type, Template.Type::Pick);
            Template.Insert(true);
        end;
        Template.TestField(Type, Template.Type::Pick);
        WorksheetName.LockTable();
        if not WorksheetName.Get(TemplateName, TemplateName, LocationCode) then begin
            WorksheetName.Init();
            WorksheetName."Worksheet Template Name" := TemplateName;
            WorksheetName.Name := TemplateName;
            WorksheetName."Location Code" := LocationCode;
            WorksheetName.Insert(true);
        end;
        WorksheetLine.LockTable();
        WorksheetLine.SetRange("Worksheet Template Name", TemplateName);
        WorksheetLine.SetRange(Name, TemplateName);
        WorksheetLine.SetRange("Location Code", LocationCode);
        if not WorksheetLine.IsEmpty() then
            Error(WorksheetNotEmptyErr, TemplateName, LocationCode);
        WorksheetLine."Worksheet Template Name" := TemplateName;
        WorksheetLine.Name := TemplateName;
        WorksheetLine."Location Code" := LocationCode;
    end;

    local procedure CheckWorksheet(var WorksheetLine: Record "Whse. Worksheet Line")
    begin
        if WorksheetLine.FindSet() then
            repeat
                if (WorksheetLine."Qty. to Handle (Base)" <= 0) or
                   (WorksheetLine."Qty. to Handle (Base)" <> WorksheetLine."Qty. Outstanding (Base)")
                then
                    Error(InsufficientQtyErr, WorksheetLine."Whse. Document No.", WorksheetLine."Whse. Document Line No.");
            until WorksheetLine.Next() = 0
        else
            Error(IncompletePickErr);
    end;

    local procedure NextBox(Pattern: Record "PeritusWH Pick Pattern"; var BoxNo: Integer; var Bin: Record Bin)
    var
        Location: Record Location;
        BinType: Record "Bin Type";
        BoxCode: Code[20];
        CreatedBin: Boolean;
    begin
        Location.Get(Pattern."Location Code");
        Bin.LockTable();
        repeat
            BoxNo += 1;
            BoxCode := CopyStr('BOX' + Format(BoxNo, 0, 9), 1, MaxStrLen(BoxCode));
            CreatedBin := false;
            if not Bin.Get(Location.Code, BoxCode) then begin
                Bin.Init();
                Bin."Location Code" := Location.Code;
                Bin.Code := BoxCode;
                if Location."Directed Put-away and Pick" then begin
                    Bin.Validate("Zone Code", Pattern."Box Zone Code");
                    Bin.TestField("Bin Type Code");
                    BinType.Get(Bin."Bin Type Code");
                    BinType.TestField(Ship, true);
                end;
                Bin.Insert(true);
                CreatedBin := true;
            end;
            if BoxIsAvailable(Bin, Pattern, Location) then
                exit;
            if CreatedBin then
                Error(NewBoxUnavailableErr, BoxCode, Location.Code);
        until false;
    end;

    local procedure BoxIsAvailable(Bin: Record Bin; Pattern: Record "PeritusWH Pick Pattern"; Location: Record Location): Boolean
    var
        ActivityLine: Record "Warehouse Activity Line";
        ShipmentLine: Record "Warehouse Shipment Line";
        ReceiptLine: Record "Warehouse Receipt Line";
        InternalPickLine: Record "Whse. Internal Pick Line";
        InternalPutAwayLine: Record "Whse. Internal Put-away Line";
        WorksheetLine: Record "Whse. Worksheet Line";
        WarehouseJournal: Record "Warehouse Journal Line";
        ItemJournal: Record "Item Journal Line";
        BinContent: Record "Bin Content";
        BinType: Record "Bin Type";
        Entry: Record "Warehouse Entry";
        EntryTotal: Record "Warehouse Entry";
    begin
        if (Bin."Block Movement" <> Bin."Block Movement"::" ") or Bin.Dedicated or Bin."Cross-Dock Bin" then
            exit(false);
        if (Bin.Code = Location."Shipment Bin Code") or (Bin.Code = Location."Receipt Bin Code") or
           (Bin.Code = Location."Adjustment Bin Code") or (Bin.Code = Location."Default Bin Code") or
           (Bin.Code = Location."Cross-Dock Bin Code") or (Bin.Code = Location."Open Shop Floor Bin Code") or
           (Bin.Code = Location."To-Assembly Bin Code") or (Bin.Code = Location."From-Assembly Bin Code") or
           (Bin.Code = Location."Asm.-to-Order Shpt. Bin Code") or (Bin.Code = Location."To-Job Bin Code")
        then
            exit(false);
        if Location."Directed Put-away and Pick" then begin
            if Bin."Zone Code" <> Pattern."Box Zone Code" then
                exit(false);
            if not BinType.Get(Bin."Bin Type Code") then
                exit(false);
            if not BinType.Ship then
                exit(false);
        end else
            if Bin."Zone Code" <> '' then
                exit(false);

        ActivityLine.SetRange("Location Code", Location.Code);
        ActivityLine.SetRange("Bin Code", Bin.Code);
        if not ActivityLine.IsEmpty() then
            exit(false);
        ShipmentLine.SetRange("Location Code", Location.Code);
        ShipmentLine.SetRange("Bin Code", Bin.Code);
        if not ShipmentLine.IsEmpty() then
            exit(false);
        ReceiptLine.SetRange("Location Code", Location.Code);
        ReceiptLine.SetRange("Bin Code", Bin.Code);
        if not ReceiptLine.IsEmpty() then
            exit(false);
        InternalPickLine.SetRange("Location Code", Location.Code);
        InternalPickLine.SetRange("To Bin Code", Bin.Code);
        if not InternalPickLine.IsEmpty() then
            exit(false);
        InternalPutAwayLine.SetRange("Location Code", Location.Code);
        InternalPutAwayLine.SetRange("From Bin Code", Bin.Code);
        if not InternalPutAwayLine.IsEmpty() then
            exit(false);
        WorksheetLine.SetRange("Location Code", Location.Code);
        WorksheetLine.SetRange("To Bin Code", Bin.Code);
        if not WorksheetLine.IsEmpty() then
            exit(false);
        WorksheetLine.SetRange("To Bin Code");
        WorksheetLine.SetRange("From Bin Code", Bin.Code);
        if not WorksheetLine.IsEmpty() then
            exit(false);
        WarehouseJournal.SetRange("Location Code", Location.Code);
        WarehouseJournal.SetRange("From Bin Code", Bin.Code);
        if not WarehouseJournal.IsEmpty() then
            exit(false);
        WarehouseJournal.SetRange("From Bin Code");
        WarehouseJournal.SetRange("To Bin Code", Bin.Code);
        if not WarehouseJournal.IsEmpty() then
            exit(false);
        ItemJournal.SetRange("Location Code", Location.Code);
        ItemJournal.SetRange("Bin Code", Bin.Code);
        if not ItemJournal.IsEmpty() then
            exit(false);
        ItemJournal.SetRange("Bin Code");
        ItemJournal.SetRange("New Bin Code", Bin.Code);
        if not ItemJournal.IsEmpty() then
            exit(false);
        ItemJournal.SetRange("Location Code");
        ItemJournal.SetRange("New Location Code", Location.Code);
        if not ItemJournal.IsEmpty() then
            exit(false);
        BinContent.SetRange("Location Code", Location.Code);
        BinContent.SetRange("Bin Code", Bin.Code);
        if BinContent.FindSet() then
            repeat
                BinContent.CalcFields("Quantity (Base)");
                if (BinContent."Quantity (Base)" <> 0) or BinContent.Fixed or BinContent.Default then
                    exit(false);
            until BinContent.Next() = 0;

        Entry.SetRange("Location Code", Location.Code);
        Entry.SetRange("Bin Code", Bin.Code);
        if Entry.FindSet() then
            repeat
                EntryTotal.SetRange("Location Code", Location.Code);
                EntryTotal.SetRange("Bin Code", Bin.Code);
                EntryTotal.SetRange("Item No.", Entry."Item No.");
                EntryTotal.SetRange("Variant Code", Entry."Variant Code");
                EntryTotal.SetRange("Lot No.", Entry."Lot No.");
                EntryTotal.SetRange("Serial No.", Entry."Serial No.");
                EntryTotal.SetRange("Package No.", Entry."Package No.");
                EntryTotal.CalcSums("Qty. (Base)");
                if EntryTotal."Qty. (Base)" <> 0 then
                    exit(false);
            until Entry.Next() = 0;
        exit(true);
    end;

    local procedure VerifyPick(var Candidates: Record "Warehouse Shipment Header" temporary; var PickNo: Code[20])
    var
        ShipmentLine: Record "Warehouse Shipment Line";
        ActivityLine: Record "Warehouse Activity Line";
        PickedQtyBase: Decimal;
    begin
        Candidates.FindSet();
        repeat
            ShipmentLine.SetRange("No.", Candidates."No.");
            ShipmentLine.FindSet();
            repeat
                ActivityLine.Reset();
                ActivityLine.SetRange("Activity Type", ActivityLine."Activity Type"::Pick);
                ActivityLine.SetRange("Action Type", ActivityLine."Action Type"::Place);
                ActivityLine.SetRange("Whse. Document Type", ActivityLine."Whse. Document Type"::Shipment);
                ActivityLine.SetRange("Whse. Document No.", ShipmentLine."No.");
                ActivityLine.SetRange("Whse. Document Line No.", ShipmentLine."Line No.");
                ActivityLine.SetRange("Original Breakbulk", false);
                ActivityLine.SetRange("Breakbulk No.", 0);
                PickedQtyBase := 0;
                if ActivityLine.FindSet() then
                    repeat
                        if PickNo = '' then
                            PickNo := ActivityLine."No.";
                        if (PickNo <> ActivityLine."No.") or (ActivityLine."Bin Code" <> ShipmentLine."Bin Code") then
                            Error(IncompletePickErr);
                        PickedQtyBase += ActivityLine."Qty. Outstanding (Base)";
                    until ActivityLine.Next() = 0;
                if PickedQtyBase <> ShipmentLine."Qty. Outstanding (Base)" then
                    Error(InsufficientQtyErr, ShipmentLine."No.", ShipmentLine."Line No.");
            until ShipmentLine.Next() = 0;
        until Candidates.Next() = 0;
        if PickNo = '' then
            Error(IncompletePickErr);
    end;

    var
        NoShipmentsErr: Label 'No shipments are available for pick pattern %1.', Comment = '%1 = pattern code';
        OrderCountErr: Label 'The order count for pick pattern %1 must be greater than zero.', Comment = '%1 = pattern code';
        AssemblyNotSupportedErr: Label 'Shipment %1 line %2 is assemble-to-order and cannot be included in a combined pick.', Comment = '%1 = shipment number, %2 = line number';
        NoOutstandingErr: Label 'Shipment %1 line %2 has no outstanding quantity.', Comment = '%1 = shipment number, %2 = line number';
        WorksheetLineErr: Label 'Could not create a pick worksheet line for shipment %1 line %2. Check for an existing worksheet line.', Comment = '%1 = shipment number, %2 = line number';
        WorksheetNotEmptyErr: Label 'Pick worksheet %1 at location %2 is not empty. Handle its existing lines before creating a combined pick.', Comment = '%1 = worksheet name, %2 = location';
        InsufficientQtyErr: Label 'The full outstanding quantity for shipment %1 line %2 could not be included in the pick.', Comment = '%1 = shipment number, %2 = line number';
        IncompletePickErr: Label 'The selected shipments could not be included completely in one warehouse pick.';
        NewBoxUnavailableErr: Label 'The new box bin %1 at location %2 is not available. Check the box zone and location setup.', Comment = '%1 = bin code, %2 = location';
}
