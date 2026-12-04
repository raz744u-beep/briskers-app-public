# Briskers UI design

Use the approved screen for the workflow you are changing as the reference. Use shared colors from `lib/core/briskers_colors.dart` and shared modal styling from `lib/core/module_modal_theme.dart`. Preserve existing workflows and permissions when restyling.

## Dialogs and forms

- Use the shared module modal theme for dialogs and sheets. Use its white light-mode surface, dark text and neutral Cancel action. Use the active module's accent for the primary action. For a shared dialog, pass the accent from the operation it confirms.
- Use the shared blue gradient for Briskers headers where the approved layout calls for a prominent header. Appointment actions use Appointments blue. Estimate actions use Estimates purple. Customer and Vehicle save actions use the shared darker Customer Save blue.
- Space editable fields so labels and borders remain distinct. Keep long forms scrollable above actions, including with the keyboard open. Check long translated labels and larger text.
- Show a clear saved state after the operation succeeds. For a website booking, display the date and time the shop selected. Treat customer message delivery as its own status.

## Lists and navigation

- Use the destination color from Settings → Navigation for its dock icon, label, page accents and primary New action. Default to burnt orange for Customers and blue for Schedule. Keep status and destructive colors semantic.

- Jobs, Tasks and Invoices use compact white cards with a colored left border, a bold reference, vehicle, single-line summary, a compact details row and the appropriate status badge. Reuse the approved cards and status styles.
- Preserve persistent bottom navigation and the single floating New action where those are part of the approved screen. Use existing curved tabs and semantic tab colors where that pattern is approved.
- The conspicuous amber website-request banner is an approved alert treatment. Keep it specific to that alert and use the module colors for the forms it opens.

## Before review

Compare the changed UI with the approved screen for the same workflow and the shared theme. Check the opening screen, the dialog, field focus, error state and successful action where applicable. Use synthetic customer details in previews. Record any deliberate design departure for Raz to review.
