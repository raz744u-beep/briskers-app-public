import '../local/local_database_provider.dart';
import 'local_customer_repository.dart';
import 'offline_customer_vehicle_admin_service.dart';
import 'website_appointment_inbox.dart';
import 'offline_customer_detail_write_service.dart';

class WebsiteRequestSave {
  const WebsiteRequestSave(this.businessId, this.request, {this.saveCustomerComplaint = false});

  final String businessId;
  final WebsiteAppointmentRequest request;
  final bool saveCustomerComplaint;

  Future<List<Map<String, dynamic>>> matches() async =>
      request.matchingCustomers(await LocalCustomerRepository().customers(businessId));

  Future<T> save<T>({
    required String? selectedCustomer,
    required String name,
    required String phone,
    required String email,
    required String year,
    required String make,
    required String model,
    required Future<T> Function(String customerId, String name, String? vehicleId, String vehicle) write,
  }) => localDatabase.transaction(() async {
    final candidates = await matches();
    final customer = candidates.where((row) => row['id'] == selectedCustomer).firstOrNull;
    if (candidates.isNotEmpty && customer == null) {
      throw StateError('Customer matches changed. Reopen the request and select a customer.');
    }
    if (selectedCustomer != null && customer == null) {
      throw StateError('The selected customer is no longer available.');
    }
    final admin = OfflineCustomerVehicleAdminService();
    if (customer != null) {
      final id = customer['id'] as String;
      final detail = await LocalCustomerRepository().customerDetail(businessId, id);
      final vehicles = (detail?['vehicles'] as List? ?? []).whereType<Map>();
      final matchingVehicles = vehicles.where((vehicle) =>
          vehicle['year']?.toString() == request.vehicleYear &&
          vehicle['make']?.toString().trim().toLowerCase() == request.vehicleMake.toLowerCase() &&
          vehicle['model']?.toString().trim().toLowerCase() == request.vehicleModel.toLowerCase()).toList();
      return write(id, customer['display_name'] as String,
          matchingVehicles.length == 1 ? matchingVehicles.single['id'] as String? : null,
          request.vehicle);
    }

    final vehicleYear = int.tryParse(year.trim());
    if (name.trim().isEmpty || (phone.trim().isEmpty && email.trim().isEmpty) ||
        vehicleYear == null || vehicleYear < 1886 || vehicleYear > DateTime.now().year + 2 ||
        make.trim().isEmpty || model.trim().isEmpty) {
      throw StateError('Enter a name, phone or email, and a valid vehicle year, make and model.');
    }
    final id = await admin.queueCustomerCreate(businessId, name: name.trim(),
        phone: phone.trim().isEmpty ? null : phone.trim(),
        email: email.trim().isEmpty ? null : email.trim());
    final vehicleId = await admin.queueVehicle(businessId, id,
        year: vehicleYear, make: make.trim(), model: model.trim());
    final result = await write(id, name.trim(), vehicleId, '$vehicleYear ${make.trim()} ${model.trim()}');
    final complaint = request.serviceNeeded.trim();
    if (saveCustomerComplaint && complaint.isNotEmpty) {
      await OfflineCustomerDetailWriteService().createCustomerNote(
        businessId, id, body: 'Customer complaint (website appointment)\n$complaint', photos: const [],
      );
    }
    return result;
  });
}
